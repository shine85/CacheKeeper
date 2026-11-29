#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
static BOOL axs_cachekeeper_output_injected;
int axs_cachekeeper_standalone_test_renameat(int from,const char *source,int to,const char *target) {
    if(!strcmp(target,"report.json")){
        int fd=openat(from,source,O_RDONLY);struct stat info;
        if(fd>=0 && !fstat(fd,&info) && info.st_size>0 && info.st_size<32*1024*1024){
            NSMutableData *bytes=[NSMutableData dataWithLength:(NSUInteger)info.st_size];ssize_t count=read(fd,bytes.mutableBytes,bytes.length);
            NSDictionary *report=count==(ssize_t)bytes.length ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            if([report[@"phase"] isEqual:@"finished"]){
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
    if(argc!=2)return 2;NSString *base=@(argv[1]);
    int result=axs_cachekeeper_diagnose_collect_with_plan(base,base,@[],.02,.1,^NSDictionary *(NSError **error){if(error)*error=[NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];return nil;},-1);
    NSString *run=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:base error:nil] firstObject],*folder=[base stringByAppendingPathComponent:run];
    if(result!=22 || !axs_cachekeeper_output_injected || [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"完成.txt"]]){fputs("FAIL: standalone: failed final report never publishes completion marker\n",stderr);return 1;}
    puts("PASS: standalone final report failure has no completion marker");return 0;
}}
