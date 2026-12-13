#import <Foundation/Foundation.h>
#import "AxsCacheKeeperStandaloneDiagnostics.h"
#import "../verify/AxsCacheKeeperVerificationSession.h"
#include <roothide.h>
#include <mach-o/dyld.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <poll.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static const int AxsCacheKeeperDiagnoseCapacityMinutes=30;

// The worker is already detached when this optional, interactive notice is read.
// Losing the terminal or reaching the deadline must never terminate that worker.
static void AxsCacheKeeperDiagnoseShowNotice(int descriptor,char *buffer,size_t used,size_t capacity,double duration) {
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+duration+5;
    while(used<capacity){
        char *end=memchr(buffer,'\n',used);
        if(end){
            NSData *line=[NSData dataWithBytes:buffer length:(size_t)(end-buffer)];
            id notice=[NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
            if(![notice isKindOfClass:NSDictionary.class] ||
               ![@[@"targetReady",@"targetReadinessChanged",@"windowClosed"] containsObject:notice[@"state"] ?: @""] ||
               ![notice[@"message"] isKindOfClass:NSString.class]) return;
            fprintf(stderr,"%s\n",[notice[@"message"] UTF8String]);
            if ([notice[@"state"] isEqual:@"windowClosed"]) return;
            size_t consumed=(size_t)(end-buffer)+1;used-=consumed;memmove(buffer,buffer+consumed,used);
            continue;
        }
        double remaining=deadline-NSProcessInfo.processInfo.systemUptime;
        if(remaining<=0)return;
        struct pollfd fd={descriptor,POLLIN|POLLHUP,0};
        int polled=poll(&fd,1,(int)ceil(remaining*1000));
        if(polled<0 && errno==EINTR)continue;
        if(polled<=0)return;
        ssize_t count=read(descriptor,buffer+used,capacity-used);
        if(count<0 && errno==EINTR)continue;
        if(count<=0)return;
        used+=(size_t)count;
    }
}

#ifndef AXS_CACHEKEEPER_DIAGNOSE_VERSION
#define AXS_CACHEKEEPER_DIAGNOSE_VERSION "development"
#endif
#ifndef AXS_CACHEKEEPER_DIAGNOSE_SOURCE
#define AXS_CACHEKEEPER_DIAGNOSE_SOURCE "unrecorded"
#endif

// Fork before any Foundation work, then exec a fresh worker. No Objective-C state
// or dispatch queue crosses fork; the launcher only waits for a persisted report.
static int AxsCacheKeeperDiagnoseBackground(int argc,char *argv[],BOOL verifying,double duration) {
    char executable[PATH_MAX];uint32_t length=sizeof(executable);
    if(_NSGetExecutablePath(executable,&length))return 30;
    int channel[2];if(pipe(channel))return 31;
    pid_t child=fork();
    if(child<0){close(channel[0]);close(channel[1]);return 32;}
    if(!child){
        close(channel[0]);if(setsid()<0)_exit(33);
        int null=open("/dev/null",O_RDWR);if(null<0)_exit(34);
        if(dup2(null,STDIN_FILENO)<0 || dup2(null,STDOUT_FILENO)<0 || dup2(null,STDERR_FILENO)<0)_exit(34);
        if(null>STDERR_FILENO)close(null);
        char descriptor[32];snprintf(descriptor,sizeof(descriptor),"%d",channel[1]);
        char **arguments=calloc((size_t)argc+3,sizeof(char *));if(!arguments)_exit(35);
        arguments[0]=executable;arguments[1]="--worker-fd";arguments[2]=descriptor;int offset=3;
        for(int i=1;i<argc;i++)if(strcmp(argv[i],"--background"))arguments[offset++]=argv[i];
        arguments[offset]=NULL;execv(executable,arguments);_exit(36);
    }
    close(channel[1]);char response[8192];size_t used=0;BOOL complete=NO,preparing=NO,invalid=NO,watchNotice=NO;
    // Eight bounded phases precede observation. The first durable preparation
    // acknowledgement still has the original 15-second startup budget.
    for(int rounds=0;rounds<(preparing ? 4800 : 150) && used<sizeof(response)-1 && !invalid;rounds++){
        struct pollfd ready={channel[0],POLLIN|POLLHUP,0};int result=poll(&ready,1,100);
        if(result<0 && errno==EINTR)continue;if(result<0)break;
        if(result>0){ssize_t count=read(channel[0],response+used,sizeof(response)-1-used);if(count<0 && errno==EINTR)continue;if(count<=0)break;used+=(size_t)count;
            char *newline;
            while((newline=memchr(response,'\n',used))){
                size_t length=(size_t)(newline-response)+1;
                @autoreleasepool {
                    NSData *data=[NSData dataWithBytes:response length:length];
                    id message=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if(![message isKindOfClass:NSDictionary.class]){invalid=YES;break;}
                    BOOL isPreparing=verifying && [message[@"state"] isEqual:@"preparing"] && !preparing;
                    BOOL isStarted=[message[@"state"] isEqual:@"started"] && (!verifying ||
                        (preparing && [message[@"phase"] isEqual:@"observing"]));
                    if(!isPreparing && !isStarted){invalid=YES;break;}
                    fwrite(response,1,length,stdout);fflush(stdout);
                    if(verifying && [message[@"message"] isKindOfClass:NSString.class])fprintf(stderr,"%s\n",[message[@"message"] UTF8String]);
                    if(isStarted && verifying && [message[@"completionMarker"] isKindOfClass:NSString.class]) {
                        NSString *marker=message[@"completionMarker"],*folder=marker.stringByDeletingLastPathComponent;
                        NSString *window=fmod(duration,60)==0 ? [NSString stringWithFormat:@"%.0f 分钟",duration/60] :
                            [NSString stringWithFormat:@"%g 秒",duration];
                        fprintf(stderr,"后台观察 %s，之后容量统计最多 %d 分钟。终端返回后采集仍可继续，无需重复运行。\n",
                            window.UTF8String,AxsCacheKeeperDiagnoseCapacityMinutes);
                        fprintf(stderr,"请等本轮 %s/%s/%s 出现，再发同目录的 report.json。\n",
                            folder.stringByDeletingLastPathComponent.lastPathComponent.UTF8String,folder.lastPathComponent.UTF8String,marker.lastPathComponent.UTF8String);
                    }
                    if(isStarted && verifying && [message[@"observationTargets"] isKindOfClass:NSArray.class])
                        watchNotice=[message[@"observationTargets"] count]>0 || [message[@"readyTargets"] count]>0;
                    preparing|=isPreparing;complete=isStarted;
                }
                used-=length;memmove(response,response+length,used);if(complete)break;
            }
            if(complete)break;
        }
    }
    if(complete && watchNotice && isatty(STDERR_FILENO) && isatty(STDIN_FILENO))
        AxsCacheKeeperDiagnoseShowNotice(channel[0],response,used,sizeof(response),duration);
    close(channel[0]);
    if(!complete){
        // This is only our newly created child, never a target application.
        kill(child,SIGTERM);
        for(int attempts=0;attempts<20;attempts++){
            pid_t done=waitpid(child,NULL,WNOHANG);if(done==child || (done<0 && errno==ECHILD))break;usleep(50000);
        }
        fputs(preparing ? "Automatic preparation did not reach observation; do not start functional acceptance. Retain the reported JSON.\n" :
            "Collector did not acknowledge a writable report; collection was not started.\n",stderr);return 37;
    }
    return 0;
}
int main(int argc,char *argv[]) {
    BOOL background=NO;int ready=-1;const char *output=NULL,*verifyTool=NULL;double seconds=90;
    for(int i=1;i<argc;i++){
        if(!strcmp(argv[i],"--background"))background=YES;
        else if(!strcmp(argv[i],"--worker-fd") && i+1<argc){char *end=NULL;long value=strtol(argv[++i],&end,10);if(!end || *end || value<3 || value>INT_MAX)return 10;ready=(int)value;}
        else if(!strcmp(argv[i],"--output") && i+1<argc)output=argv[++i];
        else if(!strcmp(argv[i],"--verify-tool") && i+1<argc)verifyTool=argv[++i];
        else if(!strcmp(argv[i],"--duration") && i+1<argc){char *end=NULL;seconds=strtod(argv[++i],&end);if(!end || *end || !isfinite(seconds) || seconds<1 || seconds>600)return 10;}
        else {fputs("Usage: ckdiagnose --background --output ABSOLUTE_DIRECTORY [--duration 90] [--verify-tool ABSOLUTE_EXECUTABLE]\n",stderr);return 10;}
    }
    if(!output || output[0]!='/' || strchr(output,'\n') || strchr(output,'\r') || (background && ready>=0))return 10;
    if(verifyTool && (verifyTool[0]!='/' || strchr(verifyTool,'\n') || strchr(verifyTool,'\r')))return 10;
    if(background)return AxsCacheKeeperDiagnoseBackground(argc,argv,verifyTool!=NULL,seconds);
    if(ready<0){fputs("Use --background to start the bounded collector.\n",stderr);return 10;}
    @autoreleasepool {
        NSString *base=[NSString stringWithUTF8String:output];if(!base)return 10;
        if(verifyTool){
            NSString *tool=[NSString stringWithUTF8String:verifyTool];if(!tool)return 10;
            return axs_cachekeeper_diagnose_collect_with_preparation(base,jbroot(@"/var/mobile/Library/CacheKeeper"),
                @[@"/var/mobile/Library/Logs/CrashReporter",@"/Library/Logs/CrashReporter"],seconds,AxsCacheKeeperDiagnoseCapacityMinutes*60,
                ^NSDictionary *(NSError **error){return axs_cachekeeper_diagnose_system_plan(error);},
                ^NSDictionary *(NSString *directory){return axs_cachekeeper_verify_session(tool,directory,
                    @AXS_CACHEKEEPER_DIAGNOSE_SOURCE,@AXS_CACHEKEEPER_DIAGNOSE_VERSION,@"ios-system-hook",45);},ready);
        }
        return axs_cachekeeper_diagnose_collect(base,jbroot(@"/var/mobile/Library/CacheKeeper"),
            @[@"/var/mobile/Library/Logs/CrashReporter",@"/Library/Logs/CrashReporter"],seconds,ready);
    }
}
