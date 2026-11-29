#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
static BOOL axs_cachekeeper_reader_replace;
static int axs_cachekeeper_reader_fstatat(int directory,const char *name,struct stat *value,int flags) {
    if(axs_cachekeeper_reader_replace && !strcmp(name,"record.plist")){
        axs_cachekeeper_reader_replace=NO;
        if(renameat(directory,"replacement.plist",directory,name))return -1;
    }
    return fstatat(directory,name,value,flags);
}
// Only the identity-recheck syscall boundary triggers a real atomic replacement.
#define fstatat axs_cachekeeper_reader_fstatat
#import "../AxsCacheKeeperCapacityStatus.h"
#undef fstatat
int main(int argc,const char *argv[]) {@autoreleasepool{
    if(argc!=2)return 2;NSString *folder=@(argv[1]);
    NSDictionary *old=@{@"value":@"old"},*replacement=@{@"value":@"new"};
    if(![old writeToFile:[folder stringByAppendingPathComponent:@"record.plist"] atomically:YES] || ![replacement writeToFile:[folder stringByAppendingPathComponent:@"replacement.plist"] atomically:YES])return 3;
    axs_cachekeeper_reader_replace=YES;NSError *error=nil;NSDictionary *details=nil;
    id result=axs_cachekeeper_capacity_read_plist_details(folder,@"record.plist",4096,&error,&details);
    if(result || error.code!=ESTALE || ![details[@"reason"] isEqual:@"changedDuringRead"] || ![details[@"readBytes"] unsignedIntegerValue]){fputs("FAIL: reader: atomic replacement remains changed rather than accepted or invalid\n",stderr);return 1;}
    result=axs_cachekeeper_capacity_read_plist_details(folder,@"record.plist",4096,&error,&details);
    if(![result isEqual:replacement] || error){fputs("FAIL: reader: next independent read observes replacement\n",stderr);return 1;}
    puts("PASS: standalone shared reader actual atomic replacement and exact bytes");return 0;
}}
