#import <Foundation/Foundation.h>
#import "AxsCacheKeeperVerificationSession.h"
#import "AxsCacheKeeperStandaloneDiagnostics.h"
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>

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
        [ready[@"functionalAcceptanceAllowed"] boolValue]==!failure,"only persisted observing state emits started with acceptance gate");
    axs_cachekeeper_session_require([report[@"processWindow"][@"startedAt"] doubleValue]>=preparationEnded &&
        [report[@"processWindow"][@"finishedAt"] doubleValue]-[report[@"processWindow"][@"startedAt"] doubleValue]>=.12,"verification does not consume observation duration");
    axs_cachekeeper_session_require(result==2 && [report[@"phase"] isEqual:@"finished"] && report[@"savedBefore"] && report[@"faultsAfter"] && report[@"capacity"],"read-only diagnostics reaches terminal report even if verification fails");
    axs_cachekeeper_session_require([report[@"functionalAcceptanceAllowed"] boolValue]==!failure &&
        [report[@"networkVerification"][@"state"] isEqual:failure ? @"failed" : @"passed"],"verification outcome remains in final report");
    puts("PASS: preparation acknowledgement, independent observation duration, verification failure retains read-only diagnostics");
}
int main(int argc,char *argv[]) {@autoreleasepool {
    if(argc>1 && !strcmp(argv[1],"--phase"))return axs_cachekeeper_session_child(argc,argv);
    axs_cachekeeper_session_require(argc==3,"scenario and fixture directory required");
    NSString *base=@(argv[2]);
    if(!strcmp(argv[1],"protocol"))axs_cachekeeper_session_protocol(base,@(argv[0]));
    else axs_cachekeeper_session_collection(base,!strcmp(argv[1],"collection-failed"));
    return 0;
}}
