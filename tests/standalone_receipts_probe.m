#import <Foundation/Foundation.h>
#include <errno.h>
#include <sys/stat.h>

// Test-only observation of the existing writer's result. Never changes its return value.
@interface NSDictionary (AxsCacheKeeperStandaloneReceiptProbe)
- (BOOL)axs_cachekeeper_standalone_writeToFile:(NSString *)path atomically:(BOOL)atomic;
@end
@implementation NSDictionary (AxsCacheKeeperStandaloneReceiptProbe)
- (BOOL)axs_cachekeeper_standalone_writeToFile:(NSString *)path atomically:(BOOL)atomic {
    BOOL result=[self writeToFile:path atomically:atomic];int observedErrno=errno;
    if(result)return YES;
    NSError *serializationError=nil,*writeError=nil;
    BOOL valid=[NSPropertyListSerialization propertyList:self isValidForFormat:NSPropertyListXMLFormat_v1_0];
    NSData *bytes=[NSPropertyListSerialization dataWithPropertyList:self format:NSPropertyListXMLFormat_v1_0 options:0 error:&serializationError];
    NSString *probe=[path stringByAppendingString:@".serialization-diagnostic.plist"];
    BOOL diagnosticWrite=bytes && [bytes writeToFile:probe options:NSDataWritingAtomic error:&writeError];
    NSError *underlying=writeError.userInfo[NSUnderlyingErrorKey];
    struct stat info={0};int parentResult=stat(path.stringByDeletingLastPathComponent.fileSystemRepresentation,&info);
    fprintf(stderr,"RECEIPT_WRITE_DIAGNOSTIC valid=%d bytes=%lu serializeDomain=%s serializeCode=%ld observedErrno=%d parentStat=%d parentMode=%o diagnosticWrite=%d writeDomain=%s writeCode=%ld underlyingDomain=%s underlyingCode=%ld\n",valid,(unsigned long)bytes.length,serializationError.domain.UTF8String ?: "none",(long)serializationError.code,observedErrno,parentResult,(unsigned)info.st_mode,diagnosticWrite,writeError.domain.UTF8String ?: "none",(long)writeError.code,underlying.domain.UTF8String ?: "none",(long)underlying.code);
    for(NSString *key in [[self allKeys] sortedArrayUsingSelector:@selector(compare:)])
        fprintf(stderr,"RECEIPT_VALUE_TYPE key=%s type=%s\n",key.UTF8String,NSStringFromClass([self[key] class]).UTF8String);
    return NO;
}
@end
#define writeToFile axs_cachekeeper_standalone_writeToFile
#import "../AxsCacheKeeperReceipts.m"
#undef writeToFile
