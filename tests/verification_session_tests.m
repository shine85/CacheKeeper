#import <Foundation/Foundation.h>
#import "AxsCacheKeeperVerificationSession.h"
#import "AxsCacheKeeperStandaloneDiagnostics.h"
#import "AxsCacheKeeperImageWriteObservation.h"
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <errno.h>

static NSString * const AxsCacheKeeperSessionTestSource=@"0123456789012345678901234567890123456789";
static void axs_cachekeeper_session_require(BOOL condition,const char *message) {
    if(!condition){fprintf(stderr,"FAIL: verification-session: %s\n",message);exit(1);}
}
static NSString *axs_cachekeeper_session_directory(NSString *base,NSString *name) {
    NSString *path=[base stringByAppendingPathComponent:name];
    axs_cachekeeper_session_require(!mkdir(path.fileSystemRepresentation,0700),"create owned fixture directory");return path;
}
static NSDictionary *axs_cachekeeper_session_read(NSString *path) {
    NSData *data=[NSData dataWithContentsOfFile:path];return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}
static NSDictionary *axs_cachekeeper_session_image_observation_fixture(void) {
    AxsCacheKeeperWriteObservation observation={0};
    axs_cachekeeper_write_epoch_begin(&observation,1,1,true,2);
    return @{@"writeObservation":axs_cachekeeper_write_observation_record(observation),
        @"ownerWriteEvidence":axs_cachekeeper_owner_write_evidence_record(&observation),
        @"ownerAttribution":axs_cachekeeper_owner_attribution_record(&observation)};
}
static int axs_cachekeeper_session_write_image_fixture(NSString *path) {
    NSDictionary *fixture=axs_cachekeeper_session_image_observation_fixture();NSError *error=nil;
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:fixture format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    axs_cachekeeper_session_require(data!=nil,"serialize producer-generated image observation fixture");
    axs_cachekeeper_session_require([data writeToFile:path options:NSDataWritingAtomic error:&error],"write producer-generated image observation fixture");
    return 0;
}
// This executable is also the protocol child. It exercises actual spawn/exit/files;
// its declared evidence scope deliberately cannot be accepted as an iOS Hook test.
static int axs_cachekeeper_session_child(int argc,char *argv[]) {
    NSMutableDictionary *arguments=[NSMutableDictionary new];
    for(int i=1;i+1<argc;i+=2)arguments[@(argv[i])]=@(argv[i+1]);
    NSString *name=[@(argv[0]) lastPathComponent];
    NSString *mode=[name hasPrefix:@"ckverify-"] ? [name substringFromIndex:9] : name;
    NSString *phase=arguments[@"--phase"],*root=arguments[@"--fixture"],*kind=arguments[@"--initializer"],*output=arguments[@"--output"];
    if(!phase || !root || !kind || ![output isEqual:[root stringByAppendingPathComponent:[NSString stringWithFormat:@"phase-%@.json",phase]]])return 10;
    if([mode isEqual:@"timeout"]){sleep(3);return 1;}
    if([mode isEqual:@"signal"]){raise(SIGTERM);return 1;}
    if([mode isEqual:@"missing"])return 0;
    NSMutableDictionary *row=[@{@"state":@"passed",@"phase":phase,@"initializer":kind,
        @"sourceRevision":AxsCacheKeeperSessionTestSource,@"toolVersion":@"test-version",
        @"evidenceScope":@"macos-orchestration-test",@"pid":@(getpid()),@"uid":@(geteuid()),
        @"processIdentity":NSUUID.UUID.UUIDString,@"networkRequestsSent":@0} mutableCopy];
    if([mode isEqual:@"source"])row[@"sourceRevision"]=@"ffffffffffffffffffffffffffffffffffffffff";
    if([mode isEqual:@"version"])row[@"toolVersion"]=@"other-version";
    if([mode isEqual:@"scope"])row[@"evidenceScope"]=@"ios-system-hook";
    if([mode isEqual:@"phase"])row[@"phase"]=@"verifier";
    if([mode isEqual:@"initializer"])row[@"initializer"]=@"other";
    if([mode isEqual:@"pid"])row[@"pid"]=@(getppid());
    if([mode isEqual:@"failed"])row[@"state"]=@"failed";
    if([mode isEqual:@"null-state"])row[@"state"]=NSNull.null;
    if([mode isEqual:@"dictionary-state"])row[@"state"]=@{};
    if([mode isEqual:@"duplicate-token"])row[@"processIdentity"]=@"same-process-token";
    if([mode hasPrefix:@"stdout-"]){
        row[@"state"]=@"failed";row[@"reason"]=@"fixture-root-owner-or-mode";
        if([mode isEqual:@"stdout-success"])row[@"state"]=@"passed";
        if([mode isEqual:@"stdout-identity"])row[@"sourceRevision"]=@"ffffffffffffffffffffffffffffffffffffffff";
        if([mode isEqual:@"stdout-pid"])row[@"pid"]=@(getppid());
        if([mode isEqual:@"stdout-token"])row[@"processIdentity"]=@"";
        if([mode isEqual:@"stdout-ascii-secret"])row[@"reason"]=@"AuthorizationToken_ABC123";
        if([mode isEqual:@"stdout-reason"])row[@"reason"]=@"invalid/private-content must never leave stdout";
        NSData *diagnostic=[NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
        if([mode isEqual:@"stdout-invalid"])diagnostic=[@"unstructured-output-must-not-be-exported" dataUsingEncoding:NSUTF8StringEncoding];
        if([mode isEqual:@"stdout-continuous"]){
            char endless[8192]={0};for(;;){ssize_t count=write(STDOUT_FILENO,endless,sizeof(endless));
                if(count<0 && errno==EINTR)continue;if(count<=0)return 9;}
        }
        if([mode isEqual:@"stdout-overflow"])diagnostic=[NSMutableData dataWithLength:512*1024];
        const char *bytes=diagnostic.bytes;NSUInteger offset=0;
        while(offset<diagnostic.length){
            ssize_t count=write(STDOUT_FILENO,bytes+offset,diagnostic.length-offset);
            if(count<0 && errno==EINTR)continue;if(count<=0)return 9;offset+=(NSUInteger)count;
        }
        if([mode isEqual:@"stdout-timeout"]){sleep(3);return 1;}
        if([mode isEqual:@"stdout-signal"]){raise(SIGTERM);return 1;}
        return [mode isEqual:@"stdout-failure"] ? 1 : 0;
    }
    NSData *json=[NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
    if([mode isEqual:@"array"])json=[@"[]" dataUsingEncoding:NSUTF8StringEncoding];
    if([mode isEqual:@"malformed"])json=[@"{" dataUsingEncoding:NSUTF8StringEncoding];
    if([mode isEqual:@"oversize"])json=[NSMutableData dataWithLength:300*1024];
    if([mode isEqual:@"symlink"]){
        NSString *target=[root stringByAppendingPathComponent:@"target.json"];
        [json writeToFile:target atomically:YES];symlink(target.fileSystemRepresentation,output.fileSystemRepresentation);
    } else if(![json writeToFile:output atomically:YES])return 9;
    if([phase isEqual:@"verifier"]){
        NSString *canary=[[root stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"preserve-canary"];
        if([mode isEqual:@"cleanup-unknown"] && [kind isEqual:@"url"])
            [[@"owned" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[root stringByAppendingPathComponent:@"unknown"] atomically:YES];
        if([mode isEqual:@"cleanup-symlink"])symlink(canary.fileSystemRepresentation,[root stringByAppendingPathComponent:@"shared"].fileSystemRepresentation);
        if([mode isEqual:@"cleanup-hardlink"])link(canary.fileSystemRepresentation,[root stringByAppendingPathComponent:@"owner.json"].fileSystemRepresentation);
        if([mode isEqual:@"cleanup-denied"]){NSString *folder=[root stringByAppendingPathComponent:@"shared"];mkdir(folder.fileSystemRepresentation,0000);}
        if([mode isEqual:@"directory-swap"]){
            NSString *moved=[root stringByAppendingString:@"-moved"];rename(root.fileSystemRepresentation,moved.fileSystemRepresentation);
            mkdir(root.fileSystemRepresentation,0700);
        }
        if([mode isEqual:@"good"]){
            NSString *folder=[root stringByAppendingPathComponent:@"shared"],*nested=[folder stringByAppendingPathComponent:@"nested"];
            mkdir(folder.fileSystemRepresentation,0700);mkdir(nested.fileSystemRepresentation,0700);
            [json writeToFile:[nested stringByAppendingPathComponent:@"owned.json"] atomically:YES];
        }
    }
    return [mode isEqual:@"nonzero"] ? 7 : 0;
}
static NSDictionary *axs_cachekeeper_session_run(NSString *tool,NSString *root,NSTimeInterval timeout) {
    return axs_cachekeeper_verify_session(tool,root,AxsCacheKeeperSessionTestSource,@"test-version",@"macos-orchestration-test",timeout);
}
static NSString *axs_cachekeeper_session_tool(NSString *base,NSString *self,NSString *mode) {
    NSString *tool=[base stringByAppendingPathComponent:[@"ckverify-" stringByAppendingString:mode]];
    axs_cachekeeper_session_require(!link(self.fileSystemRepresentation,tool.fileSystemRepresentation),"create protocol child hardlink");return tool;
}
static NSUInteger axs_cachekeeper_session_open_descriptors(void) {
    NSUInteger count=0;int limit=getdtablesize();
    for(int descriptor=0;descriptor<limit;descriptor++){
        errno=0;if(fcntl(descriptor,F_GETFD)>=0 || errno!=EBADF)count++;
    }
    return count;
}
static void axs_cachekeeper_session_failure_diagnostic(NSString *base,NSString *self,BOOL tokenOnly) {
    NSUInteger descriptorsBefore=axs_cachekeeper_session_open_descriptors();
    NSDictionary *expected=@{@"stdout-failure":@"structuredFailure",@"stdout-success":@"notFailure",
        @"stdout-identity":@"identityMismatch",@"stdout-pid":@"identityMismatch",@"stdout-token":@"identityMismatch",
        @"stdout-ascii-secret":@"invalidReason",@"stdout-continuous":@"limitExceeded",@"stdout-reason":@"invalidReason",@"stdout-invalid":@"invalidJSON",@"stdout-overflow":@"limitExceeded",
        @"stdout-timeout":@"structuredFailure",@"stdout-signal":@"structuredFailure"};
    NSArray *modes=tokenOnly ? @[@"stdout-ascii-secret"] : @[@"stdout-failure",@"stdout-success",@"stdout-identity",@"stdout-pid",@"stdout-token",
        @"stdout-ascii-secret",@"stdout-reason",@"stdout-invalid",@"stdout-overflow",@"stdout-continuous",@"stdout-timeout",@"stdout-signal"];
    for(NSString *mode in modes){
        NSString *tool=axs_cachekeeper_session_tool(base,self,mode);
        NSString *folder=axs_cachekeeper_session_directory(base,[@"output-" stringByAppendingString:mode]);
        NSDictionary *report=axs_cachekeeper_session_run(tool,folder,([mode isEqual:@"stdout-timeout"] || [mode isEqual:@"stdout-continuous"]) ? .15 : 1);
        NSDictionary *row=[report[@"phases"] firstObject],*diagnostic=row[@"childDiagnostic"];
        axs_cachekeeper_session_require([diagnostic[@"state"] isEqual:expected[mode]],
            "early child failure retains a bounded structured diagnostic without a result file");
        axs_cachekeeper_session_require([report[@"state"] isEqual:@"failed"] && [report[@"phases"] count]==1 &&
            [row[@"resultReadReason"] isEqual:@"resultMissing"] && !row[@"result"],
            "stdout never substitutes for persisted result or authorizes another phase");
        NSString *failure=[mode isEqual:@"stdout-failure"] ? @"nonzeroExit" : ([mode isEqual:@"stdout-timeout"] || [mode isEqual:@"stdout-continuous"]) ? @"timedOut" :
            [mode isEqual:@"stdout-signal"] ? @"terminatedBySignal" : @"resultMissing";
        axs_cachekeeper_session_require([row[@"reason"] isEqual:failure],
            "child diagnostic preserves actual exit and result-file failure");
        axs_cachekeeper_session_require(!diagnostic[@"raw"] && !diagnostic[@"output"] && !diagnostic[@"processIdentity"],
            "unstructured output and process tokens are not exported");
        if([mode isEqual:@"stdout-failure"])axs_cachekeeper_session_require(
            [diagnostic[@"reason"] isEqual:@"fixture-root-owner-or-mode"] && [row[@"exitCode"] isEqual:@1],
            "validated technical reason survives the early failure");
        if([mode isEqual:@"stdout-overflow"])axs_cachekeeper_session_require(
            [diagnostic[@"truncated"] isEqual:@YES] && [diagnostic[@"retainedBytes"] unsignedIntegerValue]<=256*1024 &&
            [row[@"timedOut"] isEqual:@NO],
            "large child output is drained without blocking and retained within the limit");
        if([mode isEqual:@"stdout-timeout"] || [mode isEqual:@"stdout-continuous"])
            axs_cachekeeper_session_require(!row[@"exitCode"] && [row[@"timedOut"] isEqual:@YES] && !row[@"signal"] &&
                [row[@"elapsedSeconds"] doubleValue]<2,"timeout remains exact even under continuous output");
        if([mode isEqual:@"stdout-signal"])axs_cachekeeper_session_require(!row[@"exitCode"] &&
            [row[@"timedOut"] isEqual:@NO] && [row[@"signal"] isEqual:@(SIGTERM)],"signal termination is not timeout");
        int childStatus=0;errno=0;
        axs_cachekeeper_session_require(waitpid([row[@"spawnedPID"] intValue],&childStatus,WNOHANG)==-1 && errno==ECHILD,
            "supervisor reaps the actual child before returning");
        if([mode isEqual:@"stdout-ascii-secret"])axs_cachekeeper_session_require(!diagnostic[@"reason"] &&
            ![[report description] containsString:@"AuthorizationToken_ABC123"],"ASCII secrets are never technical reasons");
        axs_cachekeeper_session_require(axs_cachekeeper_session_open_descriptors()==descriptorsBefore,
            "repeated diagnostics leave no pipe or directory descriptor behind");
    }
    puts("PASS: early child failure, stdout non-authority, invalid identity and bounded output");
}
static void axs_cachekeeper_session_protocol(NSString *base,NSString *self) {
    NSString *good=axs_cachekeeper_session_tool(base,self,@"good");
    NSString *output=axs_cachekeeper_session_directory(base,@"good-output");
    NSString *canary=[base stringByAppendingPathComponent:@"unrelated-canary"];
    axs_cachekeeper_session_require([[@"preserve" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:canary atomically:YES],"write external canary");
    NSDictionary *report=axs_cachekeeper_session_run(good,output,1);
    axs_cachekeeper_session_require([report[@"state"] isEqual:@"passed"] && [report[@"phases"] count]==8,"all four phases for both initializers run as fresh processes");
    NSMutableSet *pids=[NSMutableSet new],*roots=[NSMutableSet new];
    NSArray *phases=@[@"control-producer",@"control-verifier",@"producer",@"verifier"];
    for(NSUInteger i=0;i<8;i++){
        NSDictionary *row=report[@"phases"][i];NSString *relative=row[@"fixtureRelativePath"];
        [pids addObject:row[@"spawnedPID"]];[roots addObject:relative];
        axs_cachekeeper_session_require([row[@"state"] isEqual:@"passed"] && [row[@"phase"] isEqual:phases[i%4]] &&
            [row[@"initializer"] isEqual:i<4 ? @"path" : @"url"] && [row[@"result"][@"pid"] isEqual:row[@"spawnedPID"]],"process result matches exact requested phase and actual PID");
        axs_cachekeeper_session_require([relative hasPrefix:@"cachekeeper-verify-"] && ![relative containsString:@"/"] &&
            ![NSFileManager.defaultManager fileExistsAtPath:[output stringByAppendingPathComponent:relative]],"successful cleanup removes only owned fixture paths");
    }
    axs_cachekeeper_session_require(pids.count==8 && roots.count==2,"distinct processes and separate initializer roots");
    axs_cachekeeper_session_require([report[@"retention"] isEqual:@"cleanedOwnedFixtures"] && [report[@"fixtureCleanupPerformed"] isEqual:@YES],"successful verification confirms owned fixture cleanup");
    NSDictionary *repeated=axs_cachekeeper_session_run(good,output,1);
    axs_cachekeeper_session_require([repeated[@"state"] isEqual:@"passed"] &&
        ![roots containsObject:repeated[@"phases"][0][@"fixtureRelativePath"]],"a new session cannot reuse another session fixture");
    NSDictionary *expected=@{@"nonzero":@"nonzeroExit",@"timeout":@"timedOut",@"signal":@"terminatedBySignal",
        @"missing":@"resultMissing",@"malformed":@"resultInvalidJSON",@"array":@"resultInvalidJSON",
        @"source":@"resultIdentityMismatch",@"version":@"resultIdentityMismatch",@"scope":@"resultIdentityMismatch",
        @"phase":@"resultIdentityMismatch",@"initializer":@"resultIdentityMismatch",@"pid":@"resultPIDMismatch",
        @"failed":@"verificationFailed",@"null-state":@"verificationFailed",@"dictionary-state":@"verificationFailed",
        @"symlink":@"resultUnsafeFile",@"oversize":@"resultTooLarge",
        @"duplicate-token":@"processIdentityReused"};
    for(NSString *mode in expected){
        NSString *tool=axs_cachekeeper_session_tool(base,self,mode),*folder=axs_cachekeeper_session_directory(base,[@"output-" stringByAppendingString:mode]);
        NSTimeInterval began=NSProcessInfo.processInfo.systemUptime;
        report=axs_cachekeeper_session_run(tool,folder,[mode isEqual:@"timeout"] ? .1 : 1);
        NSDictionary *last=[report[@"phases"] lastObject];
        axs_cachekeeper_session_require([report[@"state"] isEqual:@"failed"] && [report[@"reason"] isEqual:expected[mode]],[[NSString stringWithFormat:@"%@ cannot count as pass",mode] UTF8String]);
        axs_cachekeeper_session_require([report[@"phases"] count]==([mode isEqual:@"duplicate-token"] ? 2 : 1) &&
            [last[@"state"] isEqual:@"failed"] && [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:last[@"fixtureRelativePath"]]],"first failed phase stops subsequent execution and preserves owned evidence");
        if([mode isEqual:@"timeout"])axs_cachekeeper_session_require(NSProcessInfo.processInfo.systemUptime-began<2,"timed out child is terminated and reaped within bound");
        if([mode isEqual:@"nonzero"])axs_cachekeeper_session_require([last[@"result"][@"state"] isEqual:@"passed"] && [last[@"exitCode"] isEqual:@7],"passed JSON cannot override actual nonzero exit");
    }
    for(NSString *mode in @[@"cleanup-unknown",@"cleanup-symlink",@"cleanup-hardlink",@"cleanup-denied",@"directory-swap"]){
        NSString *tool=axs_cachekeeper_session_tool(base,self,mode),*folder=axs_cachekeeper_session_directory(base,[@"output-" stringByAppendingString:mode]);
        NSString *preserve=[folder stringByAppendingPathComponent:@"preserve-canary"];
        axs_cachekeeper_session_require([[@"private-canary" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:preserve atomically:YES],"create cleanup boundary canary");
        report=axs_cachekeeper_session_run(tool,folder,1);
        axs_cachekeeper_session_require([report[@"state"] isEqual:@"failed"] && [report[@"reason"] isEqual:[mode isEqual:@"directory-swap"] ? @"fixtureDirectoryChanged" : @"fixtureCleanupFailed"],"unsafe cleanup or swapped identity cannot count as pass");
        axs_cachekeeper_session_require([[NSString stringWithContentsOfFile:preserve encoding:NSUTF8StringEncoding error:nil] isEqual:@"private-canary"],"cleanup never follows a link into unrelated data");
        NSDictionary *first=report[@"fixtures"][0];NSString *firstRoot=[folder stringByAppendingPathComponent:first[@"relativePath"]];
        axs_cachekeeper_session_require([NSFileManager.defaultManager fileExistsAtPath:firstRoot] && [report[@"retention"] isEqual:@"retainedOwnedFixtures"],"failed cleanup retains fixture for diagnosis");
        if([mode isEqual:@"cleanup-unknown"])axs_cachekeeper_session_require(
            [NSFileManager.defaultManager fileExistsAtPath:[firstRoot stringByAppendingPathComponent:@"phase-verifier.json"]],
            "unsafe second fixture prevents deletion in first fixture");
        if([mode isEqual:@"cleanup-denied"])for(NSDictionary *entry in report[@"fixtures"])
            chmod([[folder stringByAppendingPathComponent:entry[@"relativePath"]] stringByAppendingPathComponent:@"shared"].fileSystemRepresentation,0700);
    }
    NSString *linked=[base stringByAppendingPathComponent:@"linked-output"];
    axs_cachekeeper_session_require(!symlink(output.fileSystemRepresentation,linked.fileSystemRepresentation),"create linked parent");
    report=axs_cachekeeper_session_run(good,linked,1);
    axs_cachekeeper_session_require([report[@"reason"] isEqual:@"outputDirectoryUnsafe"] && ![report[@"phases"] count],"output directory symlink is rejected before spawn");
    NSString *nested=[linked stringByAppendingPathComponent:@"nested"];
    axs_cachekeeper_session_require(!mkdir(nested.fileSystemRepresentation,0700),"create nested link fixture");
    report=axs_cachekeeper_session_run(good,nested,1);
    axs_cachekeeper_session_require([report[@"reason"] isEqual:@"outputDirectoryUnsafe"],"ancestor symlink is rejected before spawn");
    axs_cachekeeper_session_require([[NSString stringWithContentsOfFile:canary encoding:NSUTF8StringEncoding error:nil] isEqual:@"preserve"],"unrelated file remains unchanged");
    report=axs_cachekeeper_session_run(@"relative-tool",output,1);
    axs_cachekeeper_session_require([report[@"reason"] isEqual:@"toolPathInvalid"],"relative tool is rejected");
    report=axs_cachekeeper_session_run([base stringByAppendingPathComponent:@"missing-tool"],output,1);
    axs_cachekeeper_session_require([report[@"reason"] isEqual:@"toolUnavailable"] && ![report[@"phases"] count],"missing executable is explicit failure");
    report=axs_cachekeeper_session_run(good,output,46);
    axs_cachekeeper_session_require([report[@"reason"] isEqual:@"phaseTimeoutInvalid"],"timeout cannot exceed 45 seconds");
    puts("PASS: actual spawn, eight phases, malformed/failed identities, exit/signal/deadline and owned-path boundaries");
}
#if !defined(AXS_CACHEKEEPER_SESSION_BASELINE) && !defined(AXS_CACHEKEEPER_TARGET_READINESS_BASELINE)
static int axs_cachekeeper_session_preparing_disconnect(NSString *base,int notifyFD,int releaseFD) {
    signal(SIGPIPE,SIG_DFL);
    return axs_cachekeeper_diagnose_collect_with_preparation([base stringByAppendingPathComponent:@"reports"],
        [base stringByAppendingPathComponent:@"plugin"],@[],.12,.1,
        ^NSDictionary *(NSError **error){(void)error;return nil;},
        ^NSDictionary *(NSString *output){
            (void)output;char value=0;ssize_t count;
            do {count=read(releaseFD,&value,1);} while(count<0 && errno==EINTR);
            close(releaseFD);
            axs_cachekeeper_session_require(count==1 && value=='R',"parent closes notification reader before releasing preparation");
            return @{@"state":@"failed",@"reason":@"controlledVerificationFailure"};
        },notifyFD);
}
static void axs_cachekeeper_session_initial_disconnect(NSString *base) {
    signal(SIGPIPE,SIG_DFL);
    int channel[2];axs_cachekeeper_session_require(!pipe(channel),"create initial handshake failure pipe");
    close(channel[0]);
    int result=axs_cachekeeper_diagnose_collect_with_plan(base,base,@[],.12,.1,
        ^NSDictionary *(NSError **error){(void)error;return nil;},channel[1]);
    axs_cachekeeper_session_require(result==23,"unacknowledged startup without preparation remains an explicit failure");
    for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:base error:nil])
        axs_cachekeeper_session_require(![NSFileManager.defaultManager fileExistsAtPath:[[base stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"完成.txt"]],"failed initial handshake cannot publish a completion marker");
    puts("PASS: disconnected initial handshake is exit23 rather than SIGPIPE or false completion");
}
static int axs_cachekeeper_session_observe_candidate(NSString *base,int fd,NSString *executable) {
    NSString *mi=@"com.xiaomi.mihome",*qq=@"com.tencent.mqq";
    NSDictionary *plan=@{@"applicationMetadata":@[@{@"bundle":mi,@"version":@"11.10.201",@"build":@"11.10.201.367",@"installationState":@"verified"},
        @{@"bundle":qq,@"version":@"9.3.90",@"build":@"9.3.90.610",@"installationState":@"verified"}],
        @"processTargets":@[@{@"bundle":mi,@"source":@"verifiedInstallationMetadata",@"executable":executable},
        @{@"bundle":qq,@"source":@"verifiedInstallationMetadata",@"executable":[executable stringByAppendingString:@"q"]}]};
    return axs_cachekeeper_diagnose_collect_with_preparation([base stringByAppendingPathComponent:@"reports"],
        [base stringByAppendingPathComponent:@"plugin"],@[],24,.1,^NSDictionary *(NSError **error){(void)error;return plan;},
        ^NSDictionary *(NSString *directory){(void)directory;return @{@"state":@"passed"};},fd);
}
static void axs_cachekeeper_session_target_readiness(NSString *base,BOOL currentChecks) {
    NSString *mi=@"com.xiaomi.mihome",*version=@"0.7.2-252.1";
    NSDictionary *installation=@{@"bundle":mi,@"version":@"11.10.201",@"build":@"11.10.201.367",@"installationState":@"verified"};
    NSDictionary *plan=@{@"applicationMetadata":@[installation]};
    NSDictionary *runtime=@{@"schemaVersion":@1,@"packageVersion":version,@"firstObserved":@110};
    NSDictionary *host=@{@"runtimeInfo":runtime,@"updated":@120,@"configurationReadState":@"readable",
        @"existingContainerGatePassed":@YES,@"sharedAccessGranted":@YES};
    AxsCacheKeeperWriteObservation observation={0};axs_cachekeeper_write_epoch_begin(&observation,1,1,true,2);
    NSDictionary *image=@{@"runtimeInfo":runtime,@"updated":@120,@"sdk":@"SDWebImage",@"eligible":@1,
        @"restricted":@1,@"writeObservation":axs_cachekeeper_write_observation_record(observation),
        @"ownerAttribution":axs_cachekeeper_owner_attribution_record(&observation),
        @"ownerWriteEvidence":axs_cachekeeper_owner_write_evidence_record(&observation),
        @"state":@"ready",@"reason":@"none",@"installationCheck":@{@"state":@"verified",@"errorCode":@0}};
    NSDictionary *process=@{@"candidateBundles":@[mi],@"association":@"executableName",@"pid":@5,@"startedSeconds":@100,@"startedMicroseconds":@0};
    NSDictionary *target=@{@"bundle":mi,@"nameSource":@"verifiedInstallationMetadata",@"state":@"nameMatched",@"matches":@1};
    NSDictionary *(^assess)(NSDictionary *,NSDictionary *,NSDictionary *,NSArray *,NSDictionary *,BOOL)=
        ^NSDictionary *(NSDictionary *metadata,NSDictionary *h,NSDictionary *i,NSArray *records,NSDictionary *entry,BOOL passed){
        NSDictionary *row=@{@"bundle":mi,@"configuration":@{@"enabled":@YES,@"mode":@"prevent"},
            @"host":@{@"state":@"available",@"data":h,@"detailScope":@"technicalSummary"},
            @"image":@{@"state":@"available",@"data":i,@"detailScope":@"technicalSummary"}};
        return axs_cachekeeper_diagnose_target_readiness(metadata,@{@"capturedAt":@130,@"configurationSource":@"available",@"apps":@[row]},
            @{@"state":@"available",@"records":records,@"targets":@[entry]},version,passed);
    };
    NSDictionary *ready=assess(plan,host,image,@[process],target,YES);
    NSDictionary *miRow=ready[@"targets"][mi];
    axs_cachekeeper_session_require([ready[@"readyTargets"] isEqual:@[mi]] && [miRow[@"state"] isEqual:@"readyToTest"] &&
        [miRow[@"scope"] isEqual:@"imageSDKCloseRecovery"],"only current MiHome image evidence admits its close-recovery test");
    for(NSString *other in @[@"com.ss.iphone.ugc.Aweme",@"com.tencent.mqq",@"com.360buy.jdmobile",@"com.baidu.netdisk",@"app.swiftgram.ios"])
        axs_cachekeeper_session_require([ready[@"targets"][other][@"state"] isEqual:@"notImplemented"],"each unimplemented private target remains outside acceptance");
    NSDictionary *(^edit)(NSDictionary *,NSString *,id)=^NSDictionary *(NSDictionary *d,NSString *k,id v){
        NSMutableDictionary *out=[d mutableCopy];if(v)out[k]=v;else [out removeObjectForKey:k];return out;
    };
    NSArray *no=@[
        assess(@{},host,image,@[process],target,YES),
        assess(plan,edit(host,@"configurationReadState",@"missing"),image,@[process],target,YES),
        assess(plan,edit(host,@"existingContainerGatePassed",@NO),image,@[process],target,YES),
        assess(plan,edit(host,@"sharedAccessGranted",@NO),image,@[process],target,YES),
        assess(plan,host,edit(image,@"runtimeInfo",edit(runtime,@"firstObserved",@109)),@[process],target,YES),
        assess(plan,host,edit(image,@"updated",@131),@[process],target,YES),
        assess(plan,host,edit(image,@"eligible",@0),@[process],target,YES),
        assess(plan,host,edit(image,@"state",@"unsupported"),@[process],target,YES),
        assess(plan,host,edit(image,@"reason",@"sourceUnknown"),@[process],target,YES),
        assess(plan,host,edit(edit(image,@"installationCheck",nil),@"latestWriterEpoch",@{@"attempts":@3}),@[process],target,YES),
        assess(plan,host,image,@[edit(process,@"startedSeconds",@125)],target,YES),
        assess(plan,host,image,@[edit(process,@"association",@"ambiguousName")],target,YES),
        assess(plan,host,image,@[process,process],edit(target,@"matches",@2),YES),
        assess(plan,host,image,@[process],target,NO)
    ];
    for(NSDictionary *decision in no){
        NSDictionary *row=decision[@"targets"][mi];
        axs_cachekeeper_session_require([decision[@"readyTargets"] isEqual:@[]] && [decision[@"observationTargets"] isEqual:@[]] &&
            [row[@"state"] isEqual:@"waitingForEvidence"] &&
            [row[@"reason"] length]>0,"missing or conflicting target evidence cannot allow manual mode changes");
    }
    NSDictionary *off=@{@"bundle":mi,@"configuration":@{@"enabled":@NO},@"image":@{@"state":@"missing"},@"host":@{@"state":@"missing"}};
    NSDictionary *snapshot=@{@"configurationSource":@"available",@"capturedAt":@130,@"apps":@[off]};
    NSDictionary *idle=@{@"state":@"available",@"records":@[],@"targets":@[edit(edit(target,@"state",@"notObserved"),@"matches",@0)]};
    NSDictionary *observe=axs_cachekeeper_diagnose_target_readiness(plan,snapshot,idle,version,YES);
    axs_cachekeeper_session_require([observe[@"targets"][mi][@"state"] isEqual:@"observationCandidate"] &&
        [observe[@"readyTargets"] isEqual:@[]] && [observe[@"observationTargets"] isEqual:@[mi]] &&
        [observe[@"message"] containsString:@"米家"] && [observe[@"message"] containsString:@"打开"] &&
        [observe[@"message"] containsString:@"无需重新运行"] &&
        ![observe[@"message"] containsString:@"可以开始操作"],"known installed MiHome can be opened for ordinary observation without admitting cache mode tests");
    NSDictionary *unconfigured=@{@"configurationSource":@"missing",@"capturedAt":@130,
        @"apps":@[edit(off,@"configuration",@{@"state":@"missing"})]};
    NSDictionary *firstRun=axs_cachekeeper_diagnose_target_readiness(plan,unconfigured,idle,version,YES);
    axs_cachekeeper_session_require([firstRun[@"targets"][mi][@"reason"] isEqual:@"configurationNotYetRecorded"] &&
        [firstRun[@"readyTargets"] isEqual:@[]] && [firstRun[@"observationTargets"] isEqual:@[mi]],
        "a missing first-run configuration permits ordinary observation only");
    NSDictionary *newVersion=@{@"applicationMetadata":@[edit(installation,@"build",@"11.10.201.368")]};
    for(NSDictionary *decision in @[axs_cachekeeper_diagnose_target_readiness(newVersion,snapshot,idle,version,YES),
        axs_cachekeeper_diagnose_target_readiness(newVersion,snapshot,idle,version,NO),
        axs_cachekeeper_diagnose_target_readiness(plan,snapshot,idle,version,NO)])
        axs_cachekeeper_session_require([decision[@"readyTargets"] isEqual:@[]] && [decision[@"observationTargets"] isEqual:@[]],
            "unverified app build or failed self-test cannot invite target operations");
    NSDictionary *older=edit(runtime,@"packageVersion",@"0.7.2-238.1");
    NSDictionary *stale=assess(plan,edit(host,@"runtimeInfo",older),edit(image,@"runtimeInfo",older),@[process],target,YES);
    axs_cachekeeper_session_require([stale[@"readyTargets"] isEqual:@[]] && [stale[@"observationTargets"] isEqual:@[mi]],
        "consistent old receipts for a known installation permit ordinary observation only");
    NSString *status=axs_cachekeeper_session_directory(base,@"Status");
    NSDictionary *config=@{mi:@{@"enabled":@YES,@"mode":@"prevent"}};
    NSMutableDictionary *hostFile=[host mutableCopy], *imageFile=[image mutableCopy];
    [hostFile addEntriesFromDictionary:@{@"schemaVersion":@1,@"source":@"hostAutomatic",@"transportTrust":@"unauthenticated",
        @"authorizationAttempted":@YES,@"authorizationCode":@0,@"configurationReadScope":@"appEnabled",
        @"previousPublishState":@"notAttempted",@"previousPublishErrorCode":@0}];
    [imageFile addEntriesFromDictionary:@{@"schemaVersion":@1,@"observed":@1,@"restricted":@1,@"writesBlocked":@0,
        @"queued":@0,@"submitted":@0,@"apiCompleted":@0,@"skipped":@0,@"pending":@0,
        @"updated":[NSDate dateWithTimeIntervalSince1970:120],@"bytesState":@"notMeasured"}];
    axs_cachekeeper_session_require([config writeToFile:[base stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES] &&
        [hostFile writeToFile:[status stringByAppendingPathComponent:[mi stringByAppendingString:@".host.plist"]] atomically:YES] &&
        [imageFile writeToFile:[status stringByAppendingPathComponent:[mi stringByAppendingString:@".imagecache.plist"]] atomically:YES],
        "write actual projected receipt fixture");
    NSDictionary *saved=axs_cachekeeper_diagnose_saved(base,@[mi]);
    NSDictionary *savedApp=[saved[@"apps"] firstObject];
    axs_cachekeeper_session_require([savedApp[@"host"][@"state"] isEqual:@"available"] &&
        [savedApp[@"image"][@"state"] isEqual:@"available"],"real saved projection accepts both target receipts");
    NSDictionary *actual=axs_cachekeeper_diagnose_target_readiness(plan,saved,
        @{@"records":@[process],@"state":@"available",@"targets":@[target]},version,YES);
    axs_cachekeeper_session_require([actual[@"readyTargets"] isEqual:@[mi]],"actual saved projection retains the fields needed to admit MiHome");
    for (NSArray *spec in @[@[@"com.tencent.mqq",@"9.3.90",@"9.3.90.610",@"qqImageFingerprint",@1,@"qqQMusicImageAsyncCloseRecovery"],
                           @[@"com.baidu.netdisk",@"13.37.5",@"13.37.5.10",@"imageFingerprint",@15,@"baiduOrdinaryImageCloseRecovery"]]) {
        NSString *bundle=spec[0];
        NSDictionary *discovery=@{@"schemaVersion":@1,@"classMask":spec[4],@"methodIndex":@0,@"stage":@"complete",@"imageKind":@"main",@"source":spec[3],@"failure":@"none"};
        if ([bundle isEqual:@"com.baidu.netdisk"]) {
            NSDictionary *relation=@{@"schemaVersion":@1,@"classPresentMask":@15,@"classNameKnownMask":@15,@"classNameEqualsMainMask":@15,
                @"classResolvedMask":@0,@"classLoadedMainMask":@0,@"classUUIDMatchesMainMask":@0,
                @"originalResolvedMask":@15,@"originalBaseIsMainMask":@15,@"originalUUIDMatchesMainMask":@15,
                @"helperResolvedMask":@3,@"helperBaseIsMainMask":@3,@"helperUUIDMatchesMainMask":@3,
                @"initializerUsesSavedOriginal":@YES,@"initializerResolved":@YES,@"initializerBaseIsMain":@YES,@"initializerUUIDMatchesMain":@YES,
                @"mainUUIDResolved":@YES,@"mainUUIDMatchesContract":@YES,@"mainLayoutChecked":@YES};
            NSDictionary *check=@{@"schemaVersion":@1,@"accepted":@YES,@"stage":@"complete",@"reason":@"none",@"methodIndex":@0,@"helperIndex":@0};
            discovery=edit(edit(edit(discovery,@"schemaVersion",@2),@"sourceCheck",check),@"loadedRelation",relation);
        }
        NSMutableDictionary *narrow=[imageFile mutableCopy];narrow[@"discoveryCheck"]=discovery;
        NSDictionary *metadata=@{@"bundle":bundle,@"version":spec[1],@"build":spec[2],@"installationState":@"verified"};
        NSDictionary *narrowPlan=@{@"applicationMetadata":@[metadata]};
        NSDictionary *narrowProcess=edit(process,@"candidateBundles",@[bundle]),*narrowTarget=edit(target,@"bundle",bundle);
        NSDictionary *narrowProcesses=@{@"state":@"available",@"records":@[narrowProcess],@"targets":@[narrowTarget]};
        NSDictionary *narrowConfig=@{bundle:@{@"enabled":@YES,@"mode":@"prevent"}};
        axs_cachekeeper_session_require([narrowConfig writeToFile:[base stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES] &&
            [hostFile writeToFile:[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".host.plist"]] atomically:YES] &&
            [narrow writeToFile:[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".imagecache.plist"]] atomically:YES],"write narrow acceptance fixture");
        NSDictionary *narrowSaved=axs_cachekeeper_diagnose_saved(base,@[bundle]);
        NSDictionary *narrowApp=[narrowSaved[@"apps"] firstObject];
        axs_cachekeeper_session_require([narrowApp[@"image"][@"data"][@"discoveryCheck"] isEqual:discovery],"saved image summary preserves exact reviewed source");
        NSDictionary *narrowReady=axs_cachekeeper_diagnose_target_readiness(narrowPlan,narrowSaved,narrowProcesses,version,YES);
        NSDictionary *capability=[narrowReady[@"targets"][bundle][@"capabilities"] firstObject];
        axs_cachekeeper_session_require([narrowReady[@"targets"][bundle][@"state"] isEqual:@"notImplemented"] &&
            [capability[@"scope"] isEqual:spec[5]] && [capability[@"state"] isEqual:@"readyToTest"] &&
            [narrowReady[@"readyCapabilities"] isEqual:@[@{@"bundle":bundle,@"scope":spec[5]}]],"only proven ordinary image capability is ready, never the private-cache parent");
        if (currentChecks && discovery[@"loadedRelation"]) {
            NSDictionary *legacy=edit(edit(edit(discovery,@"schemaVersion",@1),@"sourceCheck",nil),@"loadedRelation",nil);
            NSDictionary *mismatch=edit(discovery,@"loadedRelation",edit(discovery[@"loadedRelation"],@"mainUUIDMatchesContract",@NO));
            for (NSDictionary *old in @[legacy,mismatch]) {
                NSDictionary *envelope=edit(narrowApp[@"image"],@"data",edit(narrowApp[@"image"][@"data"],@"discoveryCheck",old));
                NSDictionary *other=edit(narrowSaved,@"apps",@[edit(narrowApp,@"image",envelope)]);
                NSDictionary *bad=axs_cachekeeper_diagnose_target_readiness(narrowPlan,other,narrowProcesses,version,YES);
                axs_cachekeeper_session_require(![bad[@"readyTargets"] count],"Baidu requires current matching source evidence");
            }
        }
        for (NSString *fault in @[@"version",@"source",@"owner",@"omittedOwner",@"producer",@"duplicate",@"selftest"]) {
            NSMutableDictionary *badPlan=[narrowPlan mutableCopy],*badSaved=[narrowSaved mutableCopy];
            NSMutableDictionary *badApp=[narrowApp mutableCopy],*badEnvelope=[badApp[@"image"] mutableCopy],*badImage=[badEnvelope[@"data"] mutableCopy];
            if ([fault isEqual:@"version"]) badPlan[@"applicationMetadata"]=@[edit(metadata,@"build",@"unknown")];
            if ([fault isEqual:@"source"]) badImage[@"discoveryCheck"]=edit(discovery,@"source",@"testPinned");
            if ([fault isEqual:@"owner"]) [badImage removeObjectForKey:@"ownerWriteEvidence"];
            if ([fault isEqual:@"omittedOwner"]) badImage[@"ownerWriteEvidence"]=@{@"schemaVersion":@1,@"scope":@"singleImageCacheEngine",@"epochs":@[@{@"epoch":@1,@"owners":@[],@"omitted":@YES}]};
            if ([fault isEqual:@"producer"]) badImage[@"runtimeInfo"]=edit(runtime,@"firstObserved",@109);
            badEnvelope[@"data"]=badImage;badApp[@"image"]=badEnvelope;badSaved[@"apps"]=@[badApp];
            if ([fault isEqual:@"duplicate"]) badPlan[@"applicationMetadata"]=@[metadata,metadata];
            NSDictionary *bad=axs_cachekeeper_diagnose_target_readiness(badPlan,badSaved,narrowProcesses,version,![fault isEqual:@"selftest"]);
            axs_cachekeeper_session_require(![bad[@"readyTargets"] containsObject:bundle],"wrong identity, source, owner, producer or self-test cannot admit narrow image scope");
        }
    }
    NSDictionary *blockedVersion=assess(newVersion,host,image,@[process],target,NO);
    NSDictionary *blockedVersionRow=blockedVersion[@"targets"][mi];
    axs_cachekeeper_session_require([blockedVersionRow[@"reason"] isEqual:@"toolVerificationFailed"] &&
        [blockedVersionRow[@"targetEvidenceReason"] isEqual:@"installationVersionNotReviewed"] &&
        [blockedVersionRow[@"blockingReasons"] isEqual:@[@"toolVerificationFailed",@"installationVersionNotReviewed"]],
        "self-test failure preserves independent target identity blockers");
    NSDictionary *blockedOld=assess(plan,edit(host,@"runtimeInfo",older),edit(image,@"runtimeInfo",older),@[process],target,NO);
    axs_cachekeeper_session_require([blockedOld[@"targets"][mi][@"targetEvidenceReason"] isEqual:@"currentProducerNotObserved"] &&
        [blockedOld[@"readyTargets"] isEqual:@[]] && [blockedOld[@"observationTargets"] isEqual:@[]],
        "old producer evidence remains visible without granting observation after self-test failure");
    NSDictionary *blockedOnly=assess(plan,host,image,@[process],target,NO);
    axs_cachekeeper_session_require([blockedOnly[@"targets"][mi][@"targetEvidenceReason"] isEqual:@"eligibleImageReceiptAndProcessObservation"] &&
        [blockedOnly[@"targets"][mi][@"blockingReasons"] isEqual:@[@"toolVerificationFailed"]] &&
        [blockedOnly[@"readyTargets"] isEqual:@[]],"independent eligibility does not bypass failed tool verification");
    if (!currentChecks) return;
    NSDictionary *missing=assess(plan,host,edit(image,@"ownerWriteEvidence",nil),@[process],target,YES);
    axs_cachekeeper_session_require([missing[@"targets"][mi][@"reason"] isEqual:@"ownerEvidenceUnavailable"] && ![missing[@"readyTargets"] count],
        "MiHome without an owner ledger cannot invite a recovery test");
    NSDictionary *writer=image[@"writeObservation"],*epoch=[writer[@"epochs"] lastObject];
    for (NSDictionary *unready in @[edit(image,@"restricted",@0),edit(image,@"writeObservation",edit(writer,@"epochs",@[edit(epoch,@"mode",@"auto")])),
        edit(image,@"writeObservation",edit(writer,@"epochs",@[edit(epoch,@"enabled",@NO)])),edit(image,@"writeObservation",edit(writer,@"truncated",@YES)),
        edit(image,@"writeObservation",edit(writer,@"epochs",@[edit(epoch,@"installation",@0)]))]) {
        NSDictionary *decision=assess(plan,host,unready,@[process],target,YES);
        axs_cachekeeper_session_require(![decision[@"readyTargets"] count],"pending policy or incomplete owner evidence cannot invite a recovery test");
    }
    NSDictionary *waiting=assess(plan,host,edit(image,@"restricted",@0),@[process],target,YES);
    axs_cachekeeper_session_require([waiting[@"observationTargets"] isEqual:@[mi]] && ![waiting[@"readyTargets"] count] &&
        [waiting[@"targets"][mi][@"reason"] isEqual:@"imagePolicyNotAdopted"],"pending adoption keeps the observation channel open without authorizing acceptance");
    NSDictionary *held=assess(plan,host,edit(image,@"restricted",@0),@[process],target,NO);
    axs_cachekeeper_session_require(![held[@"observationTargets"] count] && ![held[@"readyTargets"] count],"waiting never bypasses tool verification");
    NSDictionary *cleanWriter=edit(writer,@"epochs",@[edit(epoch,@"mode",@"clean")]);
    NSDictionary *cleanApp=edit(savedApp,@"configuration",@{@"enabled":@YES,@"mode":@"clean"});
    NSDictionary *cleanImage=edit(edit(image,@"writeObservation",cleanWriter),@"restricted",@0);
    cleanApp=edit(cleanApp,@"image",@{@"state":@"available",@"data":cleanImage});
    NSDictionary *clean=axs_cachekeeper_diagnose_target_readiness(plan,edit(saved,@"apps",@[cleanApp]),
        @{@"records":@[process],@"state":@"available",@"targets":@[target]},version,YES);
    axs_cachekeeper_session_require([clean[@"readyTargets"] isEqual:@[mi]],"clean-only stage remains available without restricted owners");
}
#endif
static void axs_cachekeeper_session_collection(NSString *base,BOOL failure) {
    int channel[2];axs_cachekeeper_session_require(!pipe(channel),"create readiness pipe");fcntl(channel[0],F_SETFL,O_NONBLOCK);
    int readDescriptor=channel[0];
    __block NSString *reportPath=nil;__block NSTimeInterval preparationEnded=0;__block BOOL prepared=NO;
    NSDictionary *(^prepare)(NSString *)=^NSDictionary *(NSString *output){
        char bytes[8192]={0};ssize_t count=read(readDescriptor,bytes,sizeof(bytes)-1);
        axs_cachekeeper_session_require(count>0,"preparing is emitted before verification starts");
        NSDictionary *message=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:(NSUInteger)count] options:0 error:nil];
        reportPath=message[@"report"];NSDictionary *current=axs_cachekeeper_session_read(reportPath);
        axs_cachekeeper_session_require([message[@"state"] isEqual:@"preparing"] && [current[@"phase"] isEqual:@"verifying"] && !current[@"processWindow"],"preparing acknowledgement cannot authorize observation");
        axs_cachekeeper_session_require([output isEqual:reportPath.stringByDeletingLastPathComponent],"verification receives collector-owned output directory");
        usleep(150000);prepared=YES;preparationEnded=NSDate.date.timeIntervalSince1970;
        return @{@"state":failure ? @"failed" : @"passed",@"reason":failure ? @"verificationFailed" : @"allPhasesPassed"};
    };
#ifdef AXS_CACHEKEEPER_SESSION_BASELINE
    (void)prepare;
    int result=axs_cachekeeper_diagnose_collect_with_plan(base,base,@[],.12,.1,^NSDictionary *(NSError **error){(void)error;return nil;},channel[1]);
#else
    int result=axs_cachekeeper_diagnose_collect_with_preparation(base,base,@[],.12,.1,^NSDictionary *(NSError **error){(void)error;return nil;},prepare,channel[1]);
#endif
    axs_cachekeeper_session_require(prepared,"verification preparation runs before observation");
    char bytes[8192]={0};ssize_t count=read(channel[0],bytes,sizeof(bytes)-1);close(channel[0]);
    NSDictionary *ready=count>0 ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:(NSUInteger)count] options:0 error:nil] : nil;
    NSDictionary *report=axs_cachekeeper_session_read(reportPath);
    axs_cachekeeper_session_require([ready[@"state"] isEqual:@"started"] && [ready[@"phase"] isEqual:@"observing"] &&
        [ready[@"functionalAcceptanceAllowed"] isEqual:@NO] && [ready[@"readyTargets"] isEqual:@[]],
        "self-test alone never invites target operations");
    axs_cachekeeper_session_require([report[@"processWindow"][@"startedAt"] doubleValue]>=preparationEnded &&
        [report[@"processWindow"][@"finishedAt"] doubleValue]-[report[@"processWindow"][@"startedAt"] doubleValue]>=.12,"verification does not consume observation duration");
    axs_cachekeeper_session_require(result==2 && [report[@"phase"] isEqual:@"finished"] && report[@"savedBefore"] && report[@"faultsAfter"] && report[@"capacity"],"read-only diagnostics reaches terminal report even if verification fails");
    axs_cachekeeper_session_require([report[@"functionalAcceptanceAllowed"] isEqual:@NO] &&
        [report[@"networkVerification"][@"state"] isEqual:failure ? @"failed" : @"passed"],"verification outcome remains in final report");
    axs_cachekeeper_session_require([report[@"targetReadiness"][@"readyTargets"] isEqual:ready[@"readyTargets"]] &&
        [report[@"targetReadinessAtEnd"][@"readyTargets"] isEqual:@[]],"finished report retains the start decision alongside its end check");
    axs_cachekeeper_session_require([report[@"acceptanceInstruction"] containsString:@"观察已结束"] &&
        ![report[@"acceptanceInstruction"] containsString:@"可以开始操作"],"terminal report has no stale operating prompt");
    puts("PASS: preparation acknowledgement, independent observation duration, verification failure retains read-only diagnostics");
}
int main(int argc,char *argv[]) {@autoreleasepool {
    if(argc>1 && !strcmp(argv[1],"--phase"))return axs_cachekeeper_session_child(argc,argv);
    if(argc==3 && !strcmp(argv[1],"write-image-fixture"))return axs_cachekeeper_session_write_image_fixture(@(argv[2]));
#if !defined(AXS_CACHEKEEPER_SESSION_BASELINE) && !defined(AXS_CACHEKEEPER_TARGET_READINESS_BASELINE)
    if(argc==5 && !strcmp(argv[1],"preparing-disconnect"))
        return axs_cachekeeper_session_preparing_disconnect(@(argv[2]),atoi(argv[3]),atoi(argv[4]));
    if(argc==5 && !strcmp(argv[1],"observe-candidate"))
        return axs_cachekeeper_session_observe_candidate(@(argv[2]),atoi(argv[3]),@(argv[4]));
#endif
    axs_cachekeeper_session_require(argc==3,"scenario and fixture directory required");
    NSString *base=@(argv[2]);
    if(!strcmp(argv[1],"protocol"))axs_cachekeeper_session_protocol(base,@(argv[0]));
    else if(!strcmp(argv[1],"failure-diagnostic"))axs_cachekeeper_session_failure_diagnostic(base,@(argv[0]),NO);
    else if(!strcmp(argv[1],"failure-diagnostic-token"))axs_cachekeeper_session_failure_diagnostic(base,@(argv[0]),YES);
#if !defined(AXS_CACHEKEEPER_SESSION_BASELINE) && !defined(AXS_CACHEKEEPER_TARGET_READINESS_BASELINE)
    else if(!strcmp(argv[1],"target-readiness"))axs_cachekeeper_session_target_readiness(base,NO);
    else if(!strcmp(argv[1],"current-readiness"))axs_cachekeeper_session_target_readiness(base,YES);
    else if(!strcmp(argv[1],"initial-disconnect"))axs_cachekeeper_session_initial_disconnect(base);
#endif
    else axs_cachekeeper_session_collection(base,!strcmp(argv[1],"collection-failed"));
    return 0;
}}
