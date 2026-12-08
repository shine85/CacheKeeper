#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
static BOOL axs_cachekeeper_output_injected;
static NSString *axs_cachekeeper_scenario;
static NSUInteger axs_cachekeeper_observing_writes;
static BOOL ck_scenario(NSString *value) { return [axs_cachekeeper_scenario isEqual:value]; }
static NSString *directoryToReplace;
int axs_cachekeeper_standalone_test_fsync(int fd) {
    int result=fsync(fd);
    if(!result && directoryToReplace){
        NSString *directory=directoryToReplace;
        directoryToReplace=nil;
        NSString *moved=[directory stringByAppendingString:@"-original"];
        if(rename(directory.fileSystemRepresentation,moved.fileSystemRepresentation) ||
           mkdir(directory.fileSystemRepresentation,0700))return -1;
        axs_cachekeeper_output_injected=YES;
        errno=ENOSPC; // A successful call need not clear an earlier errno.
    }
    return result;
}
int axs_cachekeeper_standalone_test_renameat(int from,const char *source,int to,const char *target) {
    if(ck_scenario(@"capacity-output") && !strcmp(target,"capacityRequest.plist")){
        axs_cachekeeper_output_injected=YES;errno=EACCES;return -1;
    }
    if(!strcmp(target,"report.json")){
        int fd=openat(from,source,O_RDONLY);struct stat info;
        if(fd>=0 && !fstat(fd,&info) && info.st_size>0 && info.st_size<32*1024*1024){
            NSMutableData *bytes=[NSMutableData dataWithLength:(NSUInteger)info.st_size];ssize_t count=read(fd,bytes.mutableBytes,bytes.length);
            NSDictionary *report=count==(ssize_t)bytes.length ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            if(ck_scenario(@"capacity-progress") && [report[@"phase"] isEqual:@"measuringCapacity"] && report[@"capacity"][@"progress"]){
                close(fd);axs_cachekeeper_output_injected=YES;errno=ENOSPC;return -1;
            }
            if ([report[@"phase"] isEqual:@"observing"]) axs_cachekeeper_observing_writes++;
            BOOL observationProgress = ck_scenario(@"observation-progress") &&
                [report[@"phase"] isEqual:@"observing"] && axs_cachekeeper_observing_writes == 2;
            BOOL capacityStart = (ck_scenario(@"capacity-start") || ck_scenario(@"capacity-start-persistent")) &&
                [report[@"phase"] isEqual:@"measuringCapacity"] && !report[@"capacity"][@"progress"];
            if (observationProgress || capacityStart ||
                (ck_scenario(@"capacity-start-persistent") && axs_cachekeeper_output_injected)) {
                close(fd);axs_cachekeeper_output_injected=YES;errno=ENOSPC;return -1;
            }
            if(ck_scenario(@"final") && [report[@"phase"] isEqual:@"finished"]){
                // Inject a real nonregular output at only the final publication boundary.
                if(unlinkat(to,target,0) || mkdirat(to,target,0700)){close(fd);return -1;}
                axs_cachekeeper_output_injected=YES;
            }
        }
        if(fd>=0)close(fd);
    }
    return renameat(from,source,to,target);
}
#import "../tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.h"
int main(int argc,const char *argv[]) {@autoreleasepool {
    if(argc<2 || argc>3)return 2;NSString *base=@(argv[1]);
    axs_cachekeeper_scenario = argc == 3 ? @(argv[2]) : @"final";
    if(ck_scenario(@"target-type") || ck_scenario(@"parent-identity")){
        NSString *directory=[base stringByAppendingPathComponent:@"run"];
        NSString *target=[directory stringByAppendingPathComponent:@"report.json"];
        if(mkdir(directory.fileSystemRepresentation,0700))return 2;
        BOOL replace=ck_scenario(@"parent-identity");
        if(replace)directoryToReplace=directory;
        else if(mkdir(target.fileSystemRepresentation,0700))return 2;
        errno=ENOSPC;
        NSError *error=nil;
        if(axs_cachekeeper_diagnose_write_json(@{@"state":@"running"},directory,&error) ||
           ![error.domain isEqual:NSPOSIXErrorDomain] || error.code!=(replace ? ESTALE : EISDIR) ||
           (replace && (!axs_cachekeeper_output_injected || [NSFileManager.defaultManager fileExistsAtPath:target]))){
            fputs("FAIL: standalone: rejected output uses deterministic target or directory identity error\n",stderr);return 1;
        }
        return 0;
    }
    BOOL progress = ck_scenario(@"observation-progress");
    int channel[2];if(pipe(channel))return 2;
    int result=axs_cachekeeper_diagnose_collect_with_preparation(base,base,@[],progress ? 6 : .02,.1,
        ^NSDictionary *(NSError **error){if(error)*error=[NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];return nil;},
        ^NSDictionary *(NSString *directory){(void)directory;return @{@"state":@"passed"};},channel[1]);
    NSData *handshake=[[[NSFileHandle alloc] initWithFileDescriptor:channel[0] closeOnDealloc:YES] readDataToEndOfFile];
    NSString *run=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:base error:nil] firstObject],*folder=[base stringByAppendingPathComponent:run];
    if(!ck_scenario(@"final")){
        NSString *lines=[[NSString alloc] initWithData:handshake encoding:NSUTF8StringEncoding];
        NSArray *messages=[lines componentsSeparatedByString:@"\n"];
        NSDictionary *ready=messages.count>1 ? [NSJSONSerialization JSONObjectWithData:[messages[1] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
        NSData *data=[ready[@"report"] isKindOfClass:NSString.class] ? [NSData dataWithContentsOfFile:ready[@"report"]] : nil;
        NSDictionary *report=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *capacity=report[@"capacity"];
        if(result!=22 || !axs_cachekeeper_output_injected || ![ready[@"state"] isEqual:@"started"] || !report){
            fputs("FAIL: standalone: capacity output failure fixture requires started receipt and injected write failure\n",stderr);return 1;
        }
        if (ck_scenario(@"capacity-start-persistent")) {
            if (![report[@"state"] isEqual:@"running"] ||
                [NSFileManager.defaultManager fileExistsAtPath:ready[@"completionMarker"]]) {
                fputs("FAIL: persistent report write failure retains last readable report without marker\n",stderr);return 1;
            }
            return 0;
        }
        if (progress || ck_scenario(@"capacity-start")) {
            NSString *stage = progress ? @"observationProgress" : @"capacityStart";
            NSUInteger minimumSamples = progress ? 2 : 1;
            if (![report[@"phase"] isEqual:@"finished"] || ![report[@"state"] isEqual:@"partial"] ||
                ![report[@"outputFailure"][@"stage"] isEqual:stage] ||
                ![report[@"outputFailure"][@"errorCode"] isEqual:@(ENOSPC)] ||
                ![capacity[@"state"] isEqual:@"notStarted"] || !report[@"savedAfter"] ||
                [report[@"processWindow"][@"samples"] count]<minimumSamples ||
                ![NSFileManager.defaultManager fileExistsAtPath:ready[@"completionMarker"]]) {
                fputs("FAIL: standalone: publication failure after launch must preserve observations and finish partial\n",stderr);return 1;
            }
            return 0;
        }
        NSString *reason=ck_scenario(@"capacity-output") ? @"requestWriteFailed" : @"publicationFailed";
        NSNumber *code=ck_scenario(@"capacity-output") ? @(EACCES) : @(ENOSPC);
        if(![report[@"phase"] isEqual:@"finished"] || ![report[@"state"] isEqual:@"partial"] || !report[@"savedAfter"] ||
           ![capacity[@"state"] isEqual:@"outputError"] || ![capacity[@"stopReason"] isEqual:reason] ||
           ![capacity[@"errorCode"] isEqual:code] || !capacity[@"finishedAt"] ||
           ![NSFileManager.defaultManager fileExistsAtPath:ready[@"completionMarker"]]){
            fputs("FAIL: standalone: capacity output failure publishes terminal partial report and marker\n",stderr);return 1;
        }
        puts("PASS: standalone capacity failure retains start, observations, error and completion marker");return 0;
    }
    if(result!=22 || !axs_cachekeeper_output_injected || [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"完成.txt"]]){fputs("FAIL: standalone: failed final report never publishes completion marker\n",stderr);return 1;}
    puts("PASS: standalone final report failure has no completion marker");return 0;
}}
