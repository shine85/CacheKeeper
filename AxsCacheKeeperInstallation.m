#import "AxsCacheKeeperInstallation.h"
#import "AxsCacheKeeperDirectories.h"
#import "AxsCacheKeeperContainerScope.h"
#import "AxsCacheKeeperImageMachOObservation.h"
#import <objc/message.h>
#import <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <mach-o/fat.h>
#include <libkern/OSByteOrder.h>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif

#if defined(AXS_CACHEKEEPER_INSTALLATION_TESTING)
extern ssize_t axs_cachekeeper_installation_test_read(int fd, void *buffer, size_t length);
#define axs_cachekeeper_installation_read axs_cachekeeper_installation_test_read
#else
#define axs_cachekeeper_installation_read read
#endif

static BOOL axs_cachekeeper_installation_error_detail(NSError **error, NSInteger code, NSString *message, NSDictionary *detail) {
    if (error) *error=[NSError errorWithDomain:@"dev.local.cachekeeper.installation" code:code
        userInfo:@{NSLocalizedDescriptionKey:message,@"detail":detail}];
    return NO;
}
static BOOL axs_cachekeeper_installation_error(NSError **error, NSInteger code, NSString *message,
                                              NSString *target, NSString *operation, int number) {
    return axs_cachekeeper_installation_error_detail(error,code,message,@{@"target":target,@"operation":operation,@"errno":@(number)});
}
static BOOL axs_cachekeeper_installation_string(id value, BOOL nonempty) {
    if (![value isKindOfClass:NSString.class] || (nonempty && ![value length])) return NO;
    unichar zero=0;
    return [value rangeOfString:[NSString stringWithCharacters:&zero length:1]].location==NSNotFound;
}
static BOOL axs_cachekeeper_installation_component(id value) {
    return axs_cachekeeper_installation_string(value,YES) && ![value isEqual:@"."] && ![value isEqual:@".."] &&
        [value rangeOfString:@"/"].location==NSNotFound;
}
static NSArray *axs_cachekeeper_installation_stat(struct stat st) {
    // Bit positions in diagnostic differences use this same vector, including both timestamp components.
    return @[@(st.st_dev),@(st.st_ino),@(st.st_mode),@(st.st_nlink),@(st.st_uid),@(st.st_gid),@(st.st_size),
        @(st.st_mtimespec.tv_sec),@(st.st_mtimespec.tv_nsec),@(st.st_ctimespec.tv_sec),@(st.st_ctimespec.tv_nsec)];
}
static NSUInteger axs_cachekeeper_installation_difference(id before, id after) {
    if (![before isKindOfClass:NSArray.class] || ![after isKindOfClass:NSArray.class] ||
        [before count]!=AxsCacheKeeperInstallationIdentityFieldCount || [after count]!=AxsCacheKeeperInstallationIdentityFieldCount) return NSNotFound;
    NSUInteger mask=0;
    for (NSUInteger index=0;index<AxsCacheKeeperInstallationIdentityFieldCount;index++) {
        id a=before[index],b=after[index];
        if (![a isKindOfClass:NSNumber.class] || ![b isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)a)==CFBooleanGetTypeID() || CFGetTypeID((__bridge CFTypeRef)b)==CFBooleanGetTypeID()) return NSNotFound;
        if (![a isEqual:b]) mask|=1U<<index;
    }
    return mask;
}
static BOOL axs_cachekeeper_installation_identity_error(NSError **error, NSInteger code, NSString *message,
    NSString *target, NSString *operation, NSString *comparison, NSUInteger mask, NSDictionary *resample, NSDictionary *view) {
    NSMutableDictionary *detail=[@{@"target":target,@"operation":operation,@"errno":@0} mutableCopy];
    // Malformed private snapshots are still rejected, but cannot be presented as measured stat differences.
    if (mask && mask<=AxsCacheKeeperInstallationIdentityAllFields) {
        NSMutableDictionary *identity=[@{@"schemaVersion":@1,@"comparison":comparison,@"differenceMask":@(mask)} mutableCopy];
        if (resample) identity[@"resample"]=resample;
        if (view) {identity[@"schemaVersion"]=@2;identity[@"viewObservation"]=view;}
        detail[@"identity"]=[identity copy];
    }
    return axs_cachekeeper_installation_error_detail(error,code,message,[detail copy]);
}
typedef struct {
    int (*rootPath)(const char *,struct stat *);
    int (*childPath)(int,const char *,struct stat *,int);
    int (*rootOpen)(const char *,int,...);
    int (*childOpen)(int,const char *,int,...);
    int (*fdCall)(int,struct stat *);
} AxsCacheKeeperInstallationCalls;
#if defined(AXS_CACHEKEEPER_INSTALLATION_CALL_BINDING_TESTING)
extern AxsCacheKeeperInstallationCalls axs_cachekeeper_installation_test_calls(BOOL root,AxsCacheKeeperInstallationCalls imports);
#endif
static const void *axs_cachekeeper_installation_call_address(const void *call) {
#if __has_feature(ptrauth_calls)
    return ptrauth_strip(call,ptrauth_key_function_pointer);
#else
    return call;
#endif
}
// These authenticated, typed imports are the single callable set used by this sample and resample.
static AxsCacheKeeperInstallationCalls axs_cachekeeper_installation_calls(BOOL root) {
    AxsCacheKeeperInstallationCalls calls={.rootPath=lstat,.childPath=fstatat,.rootOpen=open,.childOpen=openat,.fdCall=fstat};
#if defined(AXS_CACHEKEEPER_INSTALLATION_CALL_BINDING_TESTING)
    calls=axs_cachekeeper_installation_test_calls(root,calls);
#else
    (void)root;
#endif
    return calls;
}
static const void *axs_cachekeeper_installation_path_call(AxsCacheKeeperInstallationCalls calls,BOOL root) {
    return root ? (const void *)calls.rootPath : (const void *)calls.childPath;
}
static const void *axs_cachekeeper_installation_open_call(AxsCacheKeeperInstallationCalls calls,BOOL root) {
    return root ? (const void *)calls.rootOpen : (const void *)calls.childOpen;
}
static NSString *axs_cachekeeper_installation_call_owner(const void *call,BOOL *resolved) {
    Dl_info info={0};*resolved=NO;
    if (!call || !dladdr(axs_cachekeeper_installation_call_address(call),&info) || !info.dli_fbase || !info.dli_fname) return @"unresolved";
    *resolved=YES;const char *name=strrchr(info.dli_fname,'/');name=name ? name+1 : info.dli_fname;
    if (!strcmp(name,"libroothide.dylib")) return @"libRootHide";
    if (!strcmp(name,"libSystem.B.dylib") || !strcmp(name,"libSystem.dylib") ||
        !strcmp(name,"libsystem_kernel.dylib") || !strcmp(name,"libsystem_c.dylib")) return @"libSystem";
    return @"other";
}
static NSString *axs_cachekeeper_installation_context_name(AxsCacheKeeperInstallationContext context) {
    switch (context) {
        case AxsCacheKeeperInstallationContextHostMainBundle:return @"hostMainBundle";
        case AxsCacheKeeperInstallationContextRegistryBundle:return @"registryBundle";
        case AxsCacheKeeperInstallationContextTestInjected:return @"testInjected";
        default:return @"unspecified";
    }
}
static NSDictionary *axs_cachekeeper_installation_view(int fd,NSString *input,BOOL root,AxsCacheKeeperInstallationContext context,
    AxsCacheKeeperInstallationCalls initial,NSUInteger difference) {
    int savedErrno=errno;AxsCacheKeeperInstallationCalls final=axs_cachekeeper_installation_calls(root);
    BOOL pathResolved=NO,openResolved=NO,fdResolved=NO;
    const void *pathCall=axs_cachekeeper_installation_path_call(initial,root),*openCall=axs_cachekeeper_installation_open_call(initial,root);
    const void *fdCall=(const void *)initial.fdCall;
    NSString *pathOwner=axs_cachekeeper_installation_call_owner(pathCall,&pathResolved);
    NSString *openOwner=axs_cachekeeper_installation_call_owner(openCall,&openResolved);
    NSString *fdOwner=axs_cachekeeper_installation_call_owner(fdCall,&fdResolved);
    BOOL finalPath=NO,finalOpen=NO,finalFD=NO;
    const void *finalPathCall=axs_cachekeeper_installation_path_call(final,root),*finalOpenCall=axs_cachekeeper_installation_open_call(final,root);
    NSString *finalPathOwner=axs_cachekeeper_installation_call_owner(finalPathCall,&finalPath);
    NSString *finalOpenOwner=axs_cachekeeper_installation_call_owner(finalOpenCall,&finalOpen);
    NSString *finalFDOwner=axs_cachekeeper_installation_call_owner((const void *)final.fdCall,&finalFD);
    BOOL stable=pathResolved && openResolved && fdResolved && finalPath && finalOpen && finalFD &&
        pathCall==finalPathCall && openCall==finalOpenCall && initial.fdCall==final.fdCall &&
        [pathOwner isEqual:finalPathOwner] && [openOwner isEqual:finalOpenOwner] && [fdOwner isEqual:finalFDOwner];
    char fdPath[PATH_MAX]={0},inputResolved[PATH_MAX]={0},fdResolvedPath[PATH_MAX]={0};
    NSString *fdPathState=@"unavailable";int fdPathError=0;
#if defined(F_GETPATH)
    int fdPathResult=fcntl(fd,F_GETPATH,fdPath);fdPathError=fdPathResult ? errno : 0;
    fdPathState=fdPathResult ? @"failed" : @"success";
    if (!fdPathResult && (!memchr(fdPath,'\0',sizeof(fdPath)) || !fdPath[0])) fdPathState=@"invalidResult";
#endif
    const char *inputPath=input.fileSystemRepresentation;
    BOOL inputOK=realpath(inputPath,inputResolved)!=NULL;int inputError=inputOK ? 0 : errno;
    BOOL fdOK=NO;int fdError=0;NSString *fdState=@"notAttempted";
    if ([fdPathState isEqual:@"success"]) {
        fdOK=realpath(fdPath,fdResolvedPath)!=NULL;fdError=fdOK ? 0 : errno;fdState=fdOK ? @"success" : @"failed";
    }
    NSMutableDictionary *value=[@{@"schemaVersion":@1,@"context":axs_cachekeeper_installation_context_name(context),
        @"pathAPI":root ? @"lstat" : @"fstatatNoFollow",@"openAPI":root ? @"openSearchNoFollow" : @"openatReadNoFollow",@"fdAPI":@"fstat",
        @"pathCallOwner":pathOwner,@"openCallOwner":openOwner,@"fdCallOwner":fdOwner,
        @"pathCallResolved":@(pathResolved),@"openCallResolved":@(openResolved),@"fdCallResolved":@(fdResolved),@"callOwnersStable":@(stable),
        @"fdPathState":fdPathState,@"fdPathErrno":@(fdPathError),@"inputResolveState":inputOK ? @"success" : @"failed",@"inputResolveErrno":@(inputError),
        @"fdResolveState":fdState,@"fdResolveErrno":@(fdError),@"sameObjectNonTimeFields":@((BOOL)((difference&127)==0))} mutableCopy];
    if ([fdPathState isEqual:@"success"]) value[@"inputEqualsFDPath"]=@((BOOL)!strcmp(inputPath,fdPath));
    if (inputOK && fdOK) value[@"resolvedInputEqualsResolvedFDPath"]=@((BOOL)!strcmp(inputResolved,fdResolvedPath));
    NSDictionary *result=axs_cachekeeper_installation_view_projection(value);errno=savedErrno;return result;
}
static NSDictionary *axs_cachekeeper_installation_resample(int root, int fd, const char *name, NSString *path,
    struct stat before, struct stat opened,AxsCacheKeeperInstallationCalls calls) {
    int savedErrno=errno;
    struct stat fdAfter,pathAfter;
    int fdResult=calls.fdCall(fd,&fdAfter),fdError=fdResult ? errno : 0;
    int pathResult=path ? calls.rootPath(path.fileSystemRepresentation,&pathAfter) : calls.childPath(root,name,&pathAfter,AT_SYMLINK_NOFOLLOW);
    int pathError=pathResult ? errno : 0;
    NSMutableDictionary *result=[@{@"fdErrno":@(fdError),@"pathErrno":@(pathError)} mutableCopy];
    if (!fdResult) result[@"fdDifferenceMask"]=@(axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(opened),axs_cachekeeper_installation_stat(fdAfter)));
    if (!pathResult) result[@"pathDifferenceMask"]=@(axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(before),axs_cachekeeper_installation_stat(pathAfter)));
    if (!fdResult && !pathResult) result[@"pathFDDifferenceMask"]=@(axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(pathAfter),axs_cachekeeper_installation_stat(fdAfter)));
    NSDictionary *projection=axs_cachekeeper_installation_resample_projection(result);errno=savedErrno;return projection;
}
static NSString *axs_cachekeeper_installation_path(NSURL *url, NSError **error) {
    if (![url isKindOfClass:NSURL.class] || !url.isFileURL || !axs_cachekeeper_installation_string(url.path,YES) || !url.path.isAbsolutePath) {
        axs_cachekeeper_installation_error(error,1,@"系统安装包 URL 不可用",@"input",@"url",0);return nil;
    }
    NSString *path=url.path;
    // lstat("link/") follows a directory link; remove only trailing separators before checking.
    while (path.length>1 && [path hasSuffix:@"/"]) path=[path substringToIndex:path.length-1];
    if ([path.pathComponents containsObject:@".."] || [path.pathComponents containsObject:@"."] || !axs_cachekeeper_installation_component(path.lastPathComponent)) {
        axs_cachekeeper_installation_error(error,1,@"系统安装包路径无效",@"input",@"path",0);return nil;
    }
    return path;
}
// Resolve parent aliases such as /var, while refusing a symlink at the package root itself.
// Each view retains its own earliest sample. Time projections may differ between
// path and FD, but no field may change within either view during or across reads.
typedef struct { struct stat path; struct stat fd; } AxsCacheKeeperInstallationIdentity;
static int axs_cachekeeper_installation_open_root(NSString *path, AxsCacheKeeperInstallationIdentity *identity,AxsCacheKeeperInstallationContext context,NSError **error) {
    AxsCacheKeeperInstallationCalls calls=axs_cachekeeper_installation_calls(YES);
    struct stat before,opened;
    if (calls.rootPath(path.fileSystemRepresentation,&before)) {
        int number=errno;axs_cachekeeper_installation_error(error,2,@"无法读取安装包目录属性",@"root",@"stat",number);return -1;
    }
    if (!S_ISDIR(before.st_mode)) {
        axs_cachekeeper_installation_error(error,2,@"安装包不是目录或为链接",@"root",@"type",0);return -1;
    }
    // The root FD is used only for metadata and relative child opens, never enumeration.
    int fd=calls.rootOpen(path.fileSystemRepresentation,O_SEARCH|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if (fd<0) {
        int number=errno;axs_cachekeeper_installation_error(error,2,@"无法打开安装包目录",@"root",@"open",number);return -1;
    }
    if (calls.fdCall(fd,&opened)) {
        int number=errno;close(fd);axs_cachekeeper_installation_error(error,2,@"无法读取已打开安装目录属性",@"root",@"fstat",number);return -1;
    }
    if (!S_ISDIR(opened.st_mode)) {
        close(fd);axs_cachekeeper_installation_error(error,2,@"已打开安装包不是目录",@"root",@"type",0);return -1;
    }
    NSUInteger difference=axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(before),axs_cachekeeper_installation_stat(opened));
    if (difference & AxsCacheKeeperInstallationIdentityObjectFields) {
        NSDictionary *resample=error ? axs_cachekeeper_installation_resample(-1,fd,NULL,path,before,opened,calls) : nil;
        NSDictionary *view=error ? axs_cachekeeper_installation_view(fd,path,YES,context,calls,difference) : nil;
        close(fd);axs_cachekeeper_installation_identity_error(error,2,@"安装包目录在打开时变化",@"root",@"openIdentity",@"pathToFD",difference,resample,view);return -1;
    }
    *identity=(AxsCacheKeeperInstallationIdentity){.path=before,.fd=opened};return fd;
}
static int axs_cachekeeper_installation_open_file(int root, const char *name, NSString *target, AxsCacheKeeperInstallationIdentity *identity,NSString *input,AxsCacheKeeperInstallationContext context,NSError **error) {
    AxsCacheKeeperInstallationCalls calls=axs_cachekeeper_installation_calls(NO);
    struct stat before,opened;
    if (calls.childPath(root,name,&before,AT_SYMLINK_NOFOLLOW)) {
        int number=errno;axs_cachekeeper_installation_error(error,3,@"无法读取安装文件属性",target,@"stat",number);return -1;
    }
    if (!S_ISREG(before.st_mode)) {
        axs_cachekeeper_installation_error(error,3,@"安装文件为链接或不是普通文件",target,@"type",0);return -1;
    }
    int fd=calls.childOpen(root,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if (fd<0) {
        int number=errno;axs_cachekeeper_installation_error(error,3,@"无法打开安装文件",target,@"open",number);return -1;
    }
    if (calls.fdCall(fd,&opened)) {
        int number=errno;close(fd);axs_cachekeeper_installation_error(error,3,@"无法读取已打开安装文件属性",target,@"fstat",number);return -1;
    }
    if (!S_ISREG(opened.st_mode)) {
        close(fd);axs_cachekeeper_installation_error(error,3,@"已打开安装文件不是普通文件",target,@"type",0);return -1;
    }
    NSUInteger difference=axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(before),axs_cachekeeper_installation_stat(opened));
    if (difference & AxsCacheKeeperInstallationIdentityObjectFields) {
        NSDictionary *resample=error ? axs_cachekeeper_installation_resample(root,fd,name,nil,before,opened,calls) : nil;
        NSDictionary *view=error ? axs_cachekeeper_installation_view(fd,input,NO,context,calls,difference) : nil;
        close(fd);axs_cachekeeper_installation_identity_error(error,3,@"安装文件在打开时变化",target,@"openIdentity",@"pathToFD",difference,resample,view);return -1;
    }
    *identity=(AxsCacheKeeperInstallationIdentity){.path=before,.fd=opened};return fd;
}
// Both snapshot entrypoints retain the earliest verified FD sample; a later sample never resets it.
static BOOL axs_cachekeeper_installation_root_sample(int root,AxsCacheKeeperInstallationIdentity earliest,NSString *message,NSError **error) {
    AxsCacheKeeperInstallationCalls calls=axs_cachekeeper_installation_calls(YES);
    struct stat current;
    if (calls.fdCall(root,&current)) {
        int number=errno;return axs_cachekeeper_installation_error(error,2,message,@"root",@"snapshotStat",number);
    }
    NSUInteger difference=axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(earliest.fd),axs_cachekeeper_installation_stat(current));
    if (difference) return axs_cachekeeper_installation_identity_error(error,6,@"安装目录在读取期间变化，等待安装稳定",@"root",@"recheckIdentity",@"referenceToFD",difference,nil,nil);
    return YES;
}
static BOOL axs_cachekeeper_installation_recheck(int root, int fd, const char *name, NSString *path,
    NSString *target, AxsCacheKeeperInstallationIdentity before, NSError **error) {
    AxsCacheKeeperInstallationCalls calls=axs_cachekeeper_installation_calls(path!=nil);
    struct stat a,b;
    if (calls.fdCall(fd,&a)) {
        int number=errno;return axs_cachekeeper_installation_error(error,6,@"无法复核已打开安装身份",target,@"recheckFD",number);
    }
    if (path ? calls.rootPath(path.fileSystemRepresentation,&b) : calls.childPath(root,name,&b,AT_SYMLINK_NOFOLLOW)) {
        int number=errno;return axs_cachekeeper_installation_error(error,6,@"无法复核当前安装路径身份",target,@"recheckPath",number);
    }
    NSUInteger referenceDifference=axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(before.fd),axs_cachekeeper_installation_stat(a));
    if (referenceDifference)
        return axs_cachekeeper_installation_identity_error(error,6,@"安装文件在读取期间变化，等待安装稳定",target,@"recheckIdentity",@"referenceToFD",referenceDifference,nil,nil);
    NSUInteger pathDifference=axs_cachekeeper_installation_difference(axs_cachekeeper_installation_stat(before.path),axs_cachekeeper_installation_stat(b));
    if (pathDifference)
        return axs_cachekeeper_installation_identity_error(error,6,@"安装文件在读取期间变化，等待安装稳定",target,@"recheckIdentity",@"referenceToPath",pathDifference,nil,nil);
    return YES;
}
static BOOL axs_cachekeeper_installation_check(int root, int info, int executable, NSString *path, NSString *name,
    AxsCacheKeeperInstallationIdentity rootBefore, AxsCacheKeeperInstallationIdentity infoBefore, AxsCacheKeeperInstallationIdentity executableBefore, NSError **error) {
    return axs_cachekeeper_installation_recheck(root,root,NULL,path,@"root",rootBefore,error) &&
        axs_cachekeeper_installation_recheck(root,info,"Info.plist",nil,@"info",infoBefore,error) &&
        axs_cachekeeper_installation_recheck(root,executable,name.fileSystemRepresentation,nil,@"main",executableBefore,error);
}
static NSString *axs_cachekeeper_installation_fingerprint(NSArray *parts) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:parts options:0 error:nil];
    if (!data) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    NSMutableString *result=[NSMutableString new];
    for (NSUInteger i=0;i<sizeof(digest);i++) [result appendFormat:@"%02x",digest[i]];
    return result;
}
typedef struct {int fd;uint64_t offset,length;} AxsCacheKeeperInstallationImageReader;
static BOOL axs_cachekeeper_installation_image_read(uintptr_t address,void *buffer,size_t length,void *opaque) {
    AxsCacheKeeperInstallationImageReader *reader=opaque;
    if (address>reader->length || length>reader->length-address || reader->offset>INT64_MAX-address) return NO;
    size_t readBytes=0;NSUInteger interrupted=0;
    while (readBytes<length) {
        ssize_t count=pread(reader->fd,(unsigned char *)buffer+readBytes,length-readBytes,(off_t)(reader->offset+address+readBytes));
        if (count<0 && errno==EINTR && ++interrupted<=4) continue;
        if (count<=0) return NO;readBytes+=(size_t)count;
    }
    return YES;
}
static NSDictionary *axs_cachekeeper_installation_image_failure(NSString *reason) {
    return @{@"schemaVersion":@1,@"state":@"notVerified",@"reason":reason,@"mappingBackingIdentity":@"notVerified"};
}
NSDictionary *axs_cachekeeper_installation_image_observation(NSDictionary *snapshot,NSURL *url,NSString *version) {
    if (NSThread.isMainThread) return axs_cachekeeper_installation_image_failure(@"mainThread");
    if (!axs_cachekeeper_validate_installation_snapshot_with_context(snapshot,url,version,AxsCacheKeeperInstallationContextHostMainBundle,nil))
        return axs_cachekeeper_installation_image_failure(@"snapshot");
    NSString *path=axs_cachekeeper_installation_path(url,nil),*name=snapshot[@"_executable"];
    AxsCacheKeeperInstallationIdentity rootIdentity,fileIdentity;int root=axs_cachekeeper_installation_open_root(path,&rootIdentity,AxsCacheKeeperInstallationContextHostMainBundle,nil);
    if (root<0) return axs_cachekeeper_installation_image_failure(@"snapshot");
    int fd=axs_cachekeeper_installation_open_file(root,name.fileSystemRepresentation,@"main",&fileIdentity,[path stringByAppendingPathComponent:name],AxsCacheKeeperInstallationContextHostMainBundle,nil);
    NSDictionary *result=nil;
    @try {
        if (fd<0 || axs_cachekeeper_installation_difference(snapshot[@"_root"],axs_cachekeeper_installation_stat(rootIdentity.fd)) ||
            axs_cachekeeper_installation_difference(snapshot[@"_main"],axs_cachekeeper_installation_stat(fileIdentity.fd))) return axs_cachekeeper_installation_image_failure(@"snapshot");
        if (fileIdentity.fd.st_size<=0 || (uint64_t)fileIdentity.fd.st_size<sizeof(struct mach_header_64)) return axs_cachekeeper_installation_image_failure(@"invalid");
        AxsCacheKeeperInstallationImageReader reader={fd,0,(uint64_t)fileIdentity.fd.st_size};struct fat_header header;
        if (!axs_cachekeeper_installation_image_read(0,&header,sizeof(header),&reader)) return axs_cachekeeper_installation_image_failure(@"read");
        NSString *container=@"thin";NSData *fatTable=nil;int32_t tableSubtype=0;uint32_t magic=header.magic;
        if (magic==FAT_MAGIC || magic==FAT_CIGAM || magic==FAT_MAGIC_64 || magic==FAT_CIGAM_64) {
            BOOL swap=magic==FAT_CIGAM || magic==FAT_CIGAM_64,is64=magic==FAT_MAGIC_64 || magic==FAT_CIGAM_64;
            uint32_t architectures=swap ? OSSwapInt32(header.nfat_arch) : header.nfat_arch;
            size_t size=is64 ? sizeof(struct fat_arch_64) : sizeof(struct fat_arch);
            if (!architectures || architectures>64 || sizeof(header)+size*architectures>reader.length) return axs_cachekeeper_installation_image_failure(@"invalid");
            NSMutableData *table=[NSMutableData dataWithLength:sizeof(header)+size*architectures];
            if (!axs_cachekeeper_installation_image_read(0,table.mutableBytes,table.length,&reader)) return axs_cachekeeper_installation_image_failure(@"read");
            if (memcmp(table.bytes,&header,sizeof(header))) return axs_cachekeeper_installation_image_failure(@"changed");
            fatTable=[table copy];NSUInteger selected=0;uint64_t offset=0,length=0,starts[64]={0},sizes[64]={0};
            for (uint32_t i=0;i<architectures;i++) {
                int32_t type,sub;uint64_t start,bytes;uint32_t alignment;
                if (is64) {
                    struct fat_arch_64 arch;memcpy(&arch,(const unsigned char *)table.bytes+sizeof(header)+i*size,sizeof(arch));
                    type=swap ? (int32_t)OSSwapInt32((uint32_t)arch.cputype) : arch.cputype;sub=swap ? (int32_t)OSSwapInt32((uint32_t)arch.cpusubtype) : arch.cpusubtype;
                    start=swap ? OSSwapInt64(arch.offset) : arch.offset;bytes=swap ? OSSwapInt64(arch.size) : arch.size;alignment=swap ? OSSwapInt32(arch.align) : arch.align;
                    if (arch.reserved) return axs_cachekeeper_installation_image_failure(@"invalid");
                } else {
                    struct fat_arch arch;memcpy(&arch,(const unsigned char *)table.bytes+sizeof(header)+i*size,sizeof(arch));
                    type=swap ? (int32_t)OSSwapInt32((uint32_t)arch.cputype) : arch.cputype;sub=swap ? (int32_t)OSSwapInt32((uint32_t)arch.cpusubtype) : arch.cpusubtype;
                    start=swap ? OSSwapInt32(arch.offset) : arch.offset;bytes=swap ? OSSwapInt32(arch.size) : arch.size;alignment=swap ? OSSwapInt32(arch.align) : arch.align;
                }
                if (alignment>31 || start<table.length || start>reader.length || bytes<sizeof(struct mach_header_64) || bytes>reader.length-start ||
                    (start&((UINT64_C(1)<<alignment)-1))) return axs_cachekeeper_installation_image_failure(@"invalid");
                for (uint32_t n=0;n<i;n++) if (start<starts[n]+sizes[n] && starts[n]<start+bytes) return axs_cachekeeper_installation_image_failure(@"invalid");
                starts[i]=start;sizes[i]=bytes;
                // Inspect the installed executable independently of dyld image 0.
                // Multiple ARM64 slices cannot identify a unique on-disk candidate.
                if (type==CPU_TYPE_ARM64) {selected++;offset=start;length=bytes;tableSubtype=sub;}
            }
            if (selected!=1) return axs_cachekeeper_installation_image_failure(selected ? @"ambiguous" : @"architecture");
            reader.offset=offset;reader.length=length;container=is64 ? @"fat64" : @"fat32";
        } else if (magic!=MH_MAGIC_64) return axs_cachekeeper_installation_image_failure(@"invalid");
        NSDictionary *metadata=AxsCacheKeeperImageMachOObservation(0,axs_cachekeeper_installation_image_read,&reader);
        if (![@[@"complete",@"missingUUID"] containsObject:metadata[@"state"]])
            return axs_cachekeeper_installation_image_failure([metadata[@"state"] isEqual:@"changed"] ? @"changed" : [metadata[@"state"] isEqual:@"unreadable"] ? @"read" : @"invalid");
        if ([metadata[@"fileType"] unsignedIntValue]!=MH_EXECUTE) return axs_cachekeeper_installation_image_failure(@"invalid");
        if ([metadata[@"cpuType"] intValue]!=CPU_TYPE_ARM64 || (fatTable && [metadata[@"cpuSubtype"] intValue]!=tableSubtype))
            return axs_cachekeeper_installation_image_failure(@"architecture");
        if (fatTable) {
            AxsCacheKeeperInstallationImageReader full={fd,0,(uint64_t)fileIdentity.fd.st_size};NSMutableData *after=[NSMutableData dataWithLength:fatTable.length];
            if (!axs_cachekeeper_installation_image_read(0,after.mutableBytes,after.length,&full) || ![after isEqual:fatTable]) return axs_cachekeeper_installation_image_failure(@"changed");
        }
        if (!axs_cachekeeper_installation_recheck(root,fd,name.fileSystemRepresentation,nil,@"main",fileIdentity,nil) ||
            !axs_cachekeeper_installation_recheck(root,root,NULL,path,@"root",rootIdentity,nil) ||
            !axs_cachekeeper_validate_installation_snapshot_with_context(snapshot,url,version,AxsCacheKeeperInstallationContextHostMainBundle,nil))
            return axs_cachekeeper_installation_image_failure(@"changed");
        result=@{@"schemaVersion":@1,@"state":@"observed",@"reason":@"none",@"container":container,@"metadata":metadata,@"mappingBackingIdentity":@"notVerified"};
    } @finally {if (fd>=0) close(fd);close(root);}
    return axs_cachekeeper_installation_image_observation_projection(result);
}
NSDictionary *axs_cachekeeper_installation_snapshot_with_context(NSURL *bundleURL, NSString *bundleIdentifier, NSString *systemShortVersion,AxsCacheKeeperInstallationContext context,NSError **error) {
    if (error) *error=nil;
    if (!axs_cachekeeper_bundle_id(bundleIdentifier) || !axs_cachekeeper_installation_string(bundleIdentifier,YES)) {
        axs_cachekeeper_installation_error(error,1,@"系统安装标识无效",@"input",@"identifier",0);return nil;
    }
    if (systemShortVersion && !axs_cachekeeper_installation_string(systemShortVersion,NO)) {
        axs_cachekeeper_installation_error(error,1,@"系统安装版本类型无效",@"input",@"version",0);return nil;
    }
    NSString *path=axs_cachekeeper_installation_path(bundleURL,error);if (!path) return nil;
    AxsCacheKeeperInstallationIdentity rootStat;
    int root=axs_cachekeeper_installation_open_root(path,&rootStat,context,error);if (root<0) return nil;
    int info=-1,executable=-1;NSDictionary *result=nil;
    @try {
        AxsCacheKeeperInstallationIdentity infoStat,executableStat;
        if (!axs_cachekeeper_installation_root_sample(root,rootStat,@"无法确认安装包目录身份",error)) return nil;
        info=axs_cachekeeper_installation_open_file(root,"Info.plist",@"info",&infoStat,[path stringByAppendingPathComponent:@"Info.plist"],context,error);if (info<0) return nil;
        if (infoStat.fd.st_size<=0 || infoStat.fd.st_size>1024*1024) {
            axs_cachekeeper_installation_error(error,4,@"安装信息为空或超过 1 MiB 读取上限",@"info",@"size",0);return nil;
        }
        NSMutableData *data=[NSMutableData dataWithLength:(NSUInteger)infoStat.fd.st_size];
        size_t offset=0;NSUInteger interrupts=0;
        while (offset<data.length) {
            ssize_t count=axs_cachekeeper_installation_read(info,(unsigned char *)data.mutableBytes+offset,data.length-offset);
            int number=count<0 ? errno : 0;
            if (count<0 && number==EINTR && ++interrupts<=4) continue;
            if (count<=0) { axs_cachekeeper_installation_error(error,4,@"安装信息读取不完整",@"info",@"read",number);return nil; }
            offset+=(size_t)count;
        }
        id plist=[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil];
        if (!plist) { axs_cachekeeper_installation_error(error,5,@"无法解析安装信息",@"info",@"parse",0);return nil; }
        if (![plist isKindOfClass:NSDictionary.class]) {
            axs_cachekeeper_installation_error(error,5,@"安装信息不是字典",@"info",@"metadataType",0);return nil;
        }
        NSString *identifier=plist[@"CFBundleIdentifier"],*name=plist[@"CFBundleExecutable"],*build=plist[@"CFBundleVersion"],*version=plist[@"CFBundleShortVersionString"];
        if (!axs_cachekeeper_installation_string(identifier,YES)) {
            axs_cachekeeper_installation_error(error,5,@"安装信息标识无效",@"info",@"identifier",0);return nil;
        }
        if (![identifier isEqual:bundleIdentifier]) {
            axs_cachekeeper_installation_error(error,5,@"安装信息标识与系统登记不符",@"info",@"identifierMismatch",0);return nil;
        }
        if (!axs_cachekeeper_installation_component(name)) {
            axs_cachekeeper_installation_error(error,5,@"安装信息可执行名称无效",@"info",@"executable",0);return nil;
        }
        if (build && !axs_cachekeeper_installation_string(build,NO)) {
            axs_cachekeeper_installation_error(error,5,@"安装信息构建号类型无效",@"info",@"build",0);return nil;
        }
        if (version && !axs_cachekeeper_installation_string(version,NO)) {
            axs_cachekeeper_installation_error(error,5,@"安装信息版本类型无效",@"info",@"version",0);return nil;
        }
        if (version.length && systemShortVersion.length && ![version isEqual:systemShortVersion]) {
            axs_cachekeeper_installation_error(error,6,@"系统版本与安装包版本不一致，等待安装稳定",@"info",@"versionMismatch",0);return nil;
        }
        executable=axs_cachekeeper_installation_open_file(root,name.fileSystemRepresentation,@"main",&executableStat,[path stringByAppendingPathComponent:name],context,error);if (executable<0) return nil;
        if (!axs_cachekeeper_installation_check(root,info,executable,path,name,rootStat,infoStat,executableStat,error)) return nil;
        NSArray *rootIdentity=axs_cachekeeper_installation_stat(rootStat.fd),*infoIdentity=axs_cachekeeper_installation_stat(infoStat.fd),*executableIdentity=axs_cachekeeper_installation_stat(executableStat.fd);
        NSArray *rootPathIdentity=axs_cachekeeper_installation_stat(rootStat.path),*infoPathIdentity=axs_cachekeeper_installation_stat(infoStat.path),*executablePathIdentity=axs_cachekeeper_installation_stat(executableStat.path);
        NSString *fingerprint=axs_cachekeeper_installation_fingerprint(@[path,bundleIdentifier,version ?: @"",build ?: @"",rootIdentity,infoIdentity,executableIdentity,rootPathIdentity,infoPathIdentity,executablePathIdentity]);
        if (!fingerprint) { axs_cachekeeper_installation_error(error,5,@"无法生成安装身份",@"snapshot",@"fingerprint",0);return nil; }
        NSMutableDictionary *snapshot=[@{@"fingerprint":fingerprint,@"installationState":build.length && version.length ? @"verified" : @"versionUnknown",
            @"_path":path,@"_systemVersion":systemShortVersion ?: @"",@"_executable":name,@"_root":rootIdentity,@"_info":infoIdentity,@"_main":executableIdentity,@"_rootPath":rootPathIdentity,@"_infoPath":infoPathIdentity,@"_mainPath":executablePathIdentity,@"_identitySchema":@2} mutableCopy];
        if (build.length) snapshot[@"build"]=build;
        if (version.length) snapshot[@"version"]=version;
        result=[snapshot copy];
    } @finally { if (executable>=0) close(executable);if (info>=0) close(info);close(root); }
    return result;
}
BOOL axs_cachekeeper_validate_installation_snapshot_with_context(NSDictionary *snapshot, NSURL *currentBundleURL, NSString *currentSystemShortVersion,AxsCacheKeeperInstallationContext context,NSError **error) {
    if (error) *error=nil;
    if (![snapshot isKindOfClass:NSDictionary.class])
        return axs_cachekeeper_installation_error(error,1,@"安装身份不可用",@"snapshot",@"shape",0);
    if (!axs_cachekeeper_installation_component(snapshot[@"_executable"]))
        return axs_cachekeeper_installation_error(error,1,@"安装身份可执行名称无效",@"snapshot",@"executable",0);
    if (![snapshot[@"_identitySchema"] isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)snapshot[@"_identitySchema"])==CFBooleanGetTypeID() ||
        ![snapshot[@"_identitySchema"] isEqual:@2])
        return axs_cachekeeper_installation_error(error,1,@"安装身份缺少双视图版本",@"snapshot",@"shape",0);
    for (NSString *key in @[@"_root",@"_info",@"_main",@"_rootPath",@"_infoPath",@"_mainPath"])
        if (axs_cachekeeper_installation_difference(snapshot[key],snapshot[key])==NSNotFound)
            return axs_cachekeeper_installation_error(error,1,@"安装身份双视图字段无效",@"snapshot",@"shape",0);
    if (currentSystemShortVersion && !axs_cachekeeper_installation_string(currentSystemShortVersion,NO))
        return axs_cachekeeper_installation_error(error,1,@"系统安装版本类型无效",@"input",@"version",0);
    NSString *path=axs_cachekeeper_installation_path(currentBundleURL,error);if (!path) return NO;
    if (![path isEqual:snapshot[@"_path"]])
        return axs_cachekeeper_installation_error(error,6,@"系统安装位置已改变，旧作业已失效",@"snapshot",@"path",0);
    if (![(currentSystemShortVersion ?: @"") isEqual:snapshot[@"_systemVersion"]])
        return axs_cachekeeper_installation_error(error,6,@"系统安装版本已改变，旧作业已失效",@"snapshot",@"version",0);
    AxsCacheKeeperInstallationIdentity rootStat;
    int root=axs_cachekeeper_installation_open_root(path,&rootStat,context,error);if (root<0) return NO;
    int info=-1,executable=-1;BOOL valid=NO;
    @try {
        AxsCacheKeeperInstallationIdentity infoStat,executableStat;
        if (!axs_cachekeeper_installation_root_sample(root,rootStat,@"无法复核安装目录",error)) return NO;
        info=axs_cachekeeper_installation_open_file(root,"Info.plist",@"info",&infoStat,[path stringByAppendingPathComponent:@"Info.plist"],context,error);if (info<0) return NO;
        NSString *name=snapshot[@"_executable"];
        executable=axs_cachekeeper_installation_open_file(root,name.fileSystemRepresentation,@"main",&executableStat,[path stringByAppendingPathComponent:name],context,error);if (executable<0) return NO;
        NSUInteger rootDifference=axs_cachekeeper_installation_difference(snapshot[@"_root"],axs_cachekeeper_installation_stat(rootStat.fd));
        if (rootDifference)
            return axs_cachekeeper_installation_identity_error(error,6,@"安装目录身份已变化，旧作业已失效",@"root",@"snapshotIdentity",@"snapshotToFD",rootDifference,nil,nil);
        NSUInteger infoDifference=axs_cachekeeper_installation_difference(snapshot[@"_info"],axs_cachekeeper_installation_stat(infoStat.fd));
        if (infoDifference)
            return axs_cachekeeper_installation_identity_error(error,6,@"安装信息身份已变化，旧作业已失效",@"info",@"snapshotIdentity",@"snapshotToFD",infoDifference,nil,nil);
        NSUInteger mainDifference=axs_cachekeeper_installation_difference(snapshot[@"_main"],axs_cachekeeper_installation_stat(executableStat.fd));
        if (mainDifference)
            return axs_cachekeeper_installation_identity_error(error,6,@"主程序身份已变化，旧作业已失效",@"main",@"snapshotIdentity",@"snapshotToFD",mainDifference,nil,nil);
        for (NSArray *pair in @[@[@"root",axs_cachekeeper_installation_stat(rootStat.path)],
            @[@"info",axs_cachekeeper_installation_stat(infoStat.path)],@[@"main",axs_cachekeeper_installation_stat(executableStat.path)]]) {
            NSString *key=[NSString stringWithFormat:@"_%@Path",pair[0]];
            NSUInteger difference=axs_cachekeeper_installation_difference(snapshot[key],pair[1]);
            if (difference) return axs_cachekeeper_installation_identity_error(error,6,@"安装路径视图身份已变化，旧作业已失效",pair[0],@"snapshotIdentity",@"snapshotToPath",difference,nil,nil);
        }
        valid=axs_cachekeeper_installation_check(root,info,executable,path,name,rootStat,infoStat,executableStat,error);
    } @finally { if (executable>=0) close(executable);if (info>=0) close(info);close(root); }
    return valid;
}
NSDictionary *axs_cachekeeper_installation_snapshot(NSURL *bundleURL,NSString *bundleIdentifier,NSString *systemShortVersion,NSError **error) {
    return axs_cachekeeper_installation_snapshot_with_context(bundleURL,bundleIdentifier,systemShortVersion,AxsCacheKeeperInstallationContextUnspecified,error);
}
BOOL axs_cachekeeper_validate_installation_snapshot(NSDictionary *snapshot,NSURL *currentBundleURL,NSString *currentSystemShortVersion,NSError **error) {
    return axs_cachekeeper_validate_installation_snapshot_with_context(snapshot,currentBundleURL,currentSystemShortVersion,AxsCacheKeeperInstallationContextUnspecified,error);
}
static id axs_cachekeeper_installation_property(id object, NSString *name) {
    SEL selector=NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id(*)(id,SEL))objc_msgSend)(object,selector) : nil;
}
// These private system getters are object-returning, zero-argument selectors in the checked SDK.
// A missing getter, nil response, and incompatible runtime signature remain separate facts.
static id axs_cachekeeper_coverage_property(id object, NSString *name, NSString **state) {
    SEL selector=NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) { *state=@"missingSelector";return nil; }
    NSMethodSignature *signature=[object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments!=2 || signature.methodReturnType[0]!='@' ||
        signature.methodReturnLength!=sizeof(id)) { *state=@"invalid";return nil; }
    @try {
        id value=((id(*)(id,SEL))objc_msgSend)(object,selector);
        *state=value ? @"available" : @"unavailable";return value;
    } @catch (NSException *exception) {
        (void)exception;*state=@"invalid";return nil;
    }
}
static id axs_cachekeeper_registry_app(NSString *bundle) {
    if (NSThread.isMainThread || !axs_cachekeeper_bundle_id(bundle)) return nil;
    Class proxy=NSClassFromString(@"LSApplicationProxy");SEL lookup=NSSelectorFromString(@"applicationProxyForIdentifier:");
    return [proxy respondsToSelector:lookup] ? ((id(*)(id,SEL,id))objc_msgSend)(proxy,lookup,bundle) : nil;
}
NSDictionary *axs_cachekeeper_registry_containers(NSString *bundle) {
    id app=axs_cachekeeper_registry_app(bundle);
    if (!app) return nil;
    NSString *state=nil;
    id provided=axs_cachekeeper_coverage_property(app,@"dataContainerURL",&state);
    NSURL *home=axs_cachekeeper_container_url(provided);
    BOOL rejected=!home && (provided!=nil || [state isEqual:@"invalid"]);
    NSDictionary *groups=axs_cachekeeper_valid_group_homes(axs_cachekeeper_coverage_property(app,@"groupContainerURLs",&state));
    NSMutableDictionary *context=[@{@"groups":groups,@"homeWasRejected":@(rejected)} mutableCopy];
    if (home) context[@"home"]=home;
    return context;
}
NSDictionary *axs_cachekeeper_registry_installation(NSString *bundle,NSDictionary *previous) {
    id app=axs_cachekeeper_registry_app(bundle);
    if (!app) return nil;
    NSString *state=nil;
    NSURL *url=axs_cachekeeper_coverage_property(app,@"bundleURL",&state);
    NSString *version=axs_cachekeeper_coverage_property(app,@"shortVersionString",&state);
    if (previous) return axs_cachekeeper_validate_installation_snapshot_with_context(previous,url,version,
        AxsCacheKeeperInstallationContextRegistryBundle,nil) ? previous : nil;
    return axs_cachekeeper_installation_snapshot_with_context(url,bundle,version,AxsCacheKeeperInstallationContextRegistryBundle,nil);
}
static NSString *axs_cachekeeper_coverage_url(id value) {
    if (![value isKindOfClass:NSURL.class]) return nil;
    NSURL *url=value;
    if (!url.isFileURL || url.host.length || url.user.length || url.password.length || url.port || url.query || url.fragment ||
        !axs_cachekeeper_installation_string(url.absoluteString,YES) || url.absoluteString.length>PATH_MAX ||
        !axs_cachekeeper_installation_string(url.path,YES) || !url.path.isAbsolutePath || [url.path isEqual:@"/"] ||
        [url.path.pathComponents containsObject:@".."] || [url.path.pathComponents containsObject:@"."]) return nil;
    // Exact URL string identity only: do not resolve aliases, stat directories, or imply physical uniqueness.
    return url.absoluteString;
}
static NSArray *axs_cachekeeper_coverage_count_keys(void) {
    return @[@"observedSourceCount",@"missingSelectorCount",@"notProvidedCount",@"invalidSourceCount",@"invalidAssociationCount",
        @"ownerMismatchCount",@"unavailableOwnerCount",@"truncatedCount"];
}
static NSMutableDictionary *axs_cachekeeper_coverage_role(void) {
    NSMutableDictionary *role=[NSMutableDictionary new];
    for (NSString *key in axs_cachekeeper_coverage_count_keys()) role[key]=@0;
    role[@"_associations"]=[NSMutableDictionary new];role[@"_invalidAssociations"]=[NSMutableSet new];
    role[@"_ownerSources"]=[NSMutableDictionary new];role[@"_ownerObserved"]=[NSMutableDictionary new];return role;
}
static void axs_cachekeeper_coverage_increment(NSMutableDictionary *role, NSString *key) {
    role[key]=@([role[key] unsignedIntegerValue]+1);
}
static BOOL axs_cachekeeper_coverage_source(NSMutableDictionary *role, NSString *state) {
    if ([state isEqual:@"available"]) return YES;
    axs_cachekeeper_coverage_increment(role,[state isEqual:@"missingSelector"] ? @"missingSelectorCount" :
        [state isEqual:@"invalid"] ? @"invalidSourceCount" : @"notProvidedCount");return NO;
}
// Validated bundle/group identifiers exclude ':', so this pair encoding is
// unambiguous. NSArray hashes only its count and makes large role tables collide.
static NSString *axs_cachekeeper_coverage_pair(NSString *owner, NSString *identifier) {
    return [NSString stringWithFormat:@"%@:%@",owner,identifier];
}
static void axs_cachekeeper_coverage_associate(NSMutableDictionary *role, NSString *identity, NSString *url) {
    NSMutableDictionary *associations=role[@"_associations"];NSMutableSet *invalid=role[@"_invalidAssociations"];
    if ([invalid containsObject:identity]) return;
    NSString *previous=associations[identity];
    if (previous && ![previous isEqual:url]) {
        [associations removeObjectForKey:identity];[invalid addObject:identity];
        axs_cachekeeper_coverage_increment(role,@"invalidAssociationCount");return;
    }
    associations[identity]=url;
}
static BOOL axs_cachekeeper_coverage_budget(NSMutableDictionary *role, NSUInteger *used) {
    // Shared per-role work budget bounds private URL/identifier sets across all owners.
    if (*used>=16384) { axs_cachekeeper_coverage_increment(role,@"truncatedCount");return NO; }
    (*used)++;return YES;
}
static void axs_cachekeeper_coverage_registration_sample(id proxy, NSString *owner, NSMutableDictionary *home,
    NSMutableDictionary *group, NSMutableDictionary *extension, NSUInteger *groupUsed, NSUInteger *extensionUsed) {
    NSString *state=nil;
    id value=axs_cachekeeper_coverage_property(proxy,@"dataContainerURL",&state);
    if ([state isEqual:@"unavailable"]) {
        // A present dataContainerURL getter returning nil explicitly reports no independent home.
        axs_cachekeeper_coverage_increment(home,@"observedSourceCount");axs_cachekeeper_coverage_increment(home,@"notProvidedCount");
    } else if (axs_cachekeeper_coverage_source(home,state)) {
        NSString *url=axs_cachekeeper_coverage_url(value);
        if (url) { axs_cachekeeper_coverage_increment(home,@"observedSourceCount");axs_cachekeeper_coverage_associate(home,axs_cachekeeper_coverage_pair(owner,@"home"),url); }
        else axs_cachekeeper_coverage_increment(home,@"invalidSourceCount");
    }
    value=axs_cachekeeper_coverage_property(proxy,@"groupContainerURLs",&state);
    if (axs_cachekeeper_coverage_source(group,state)) {
        if (![value isKindOfClass:NSDictionary.class]) axs_cachekeeper_coverage_increment(group,@"invalidSourceCount");
        else {
            axs_cachekeeper_coverage_increment(group,@"observedSourceCount");
            for (id identifier in value) {
                if (!axs_cachekeeper_coverage_budget(group,groupUsed)) break;
                NSString *url=axs_cachekeeper_coverage_url(value[identifier]);
                if (!axs_cachekeeper_bundle_id(identifier) || !url) axs_cachekeeper_coverage_increment(group,@"invalidAssociationCount");
                else axs_cachekeeper_coverage_associate(group,axs_cachekeeper_coverage_pair(owner,identifier),url);
            }
        }
    }
    // Extensions and groups are sampled even when no independent home exists.
    value=axs_cachekeeper_coverage_property(proxy,@"plugInKitPlugins",&state);
    if (!axs_cachekeeper_coverage_source(extension,state)) return;
    if (![value isKindOfClass:NSArray.class]) { axs_cachekeeper_coverage_increment(extension,@"invalidSourceCount");return; }
    axs_cachekeeper_coverage_increment(extension,@"observedSourceCount");
    for (id plugin in value) {
        if (!axs_cachekeeper_coverage_budget(extension,extensionUsed)) break;
        NSString *identifierState=nil,*parentState=nil,*ownerState=nil,*urlState=nil;
        id identifier=axs_cachekeeper_coverage_property(plugin,@"pluginIdentifier",&identifierState);
        if (!axs_cachekeeper_bundle_id(identifier)) {
            if (![identifierState isEqual:@"available"]) axs_cachekeeper_coverage_source(extension,identifierState);
            axs_cachekeeper_coverage_increment(extension,@"invalidAssociationCount");continue;
        }
        id parent=axs_cachekeeper_coverage_property(plugin,@"containingBundle",&parentState);
        id containingOwner=parent ? axs_cachekeeper_coverage_property(parent,@"bundleIdentifier",&ownerState) : nil;
        if (!axs_cachekeeper_bundle_id(containingOwner)) {
            if (![parentState isEqual:@"available"]) axs_cachekeeper_coverage_source(extension,parentState);
            else if (![ownerState isEqual:@"available"]) axs_cachekeeper_coverage_source(extension,ownerState);
            axs_cachekeeper_coverage_increment(extension,@"unavailableOwnerCount");continue;
        }
        if (![containingOwner isEqual:owner]) { axs_cachekeeper_coverage_increment(extension,@"ownerMismatchCount");continue; }
        // Plugin identity spans owners; a contradictory observation revokes the ID for this sample.
        NSString *identity=identifier;
        NSMutableSet *invalid=extension[@"_invalidAssociations"];
        if ([invalid containsObject:identity]) continue;
        NSMutableDictionary *owners=extension[@"_pluginOwners"];
        if (!owners) extension[@"_pluginOwners"]=owners=[NSMutableDictionary new];
        NSString *previousOwner=owners[identifier];
        if (previousOwner && ![previousOwner isEqual:owner]) {
            [extension[@"_associations"] removeObjectForKey:identity];[invalid addObject:identity];
            axs_cachekeeper_coverage_increment(extension,@"invalidAssociationCount");continue;
        }
        owners[identifier]=owner;
        id dataURL=axs_cachekeeper_coverage_property(plugin,@"dataContainerURL",&urlState);
        if (!axs_cachekeeper_coverage_source(extension,urlState)) continue;
        NSString *url=axs_cachekeeper_coverage_url(dataURL);
        if (!url) { axs_cachekeeper_coverage_increment(extension,@"invalidAssociationCount");continue; }
        axs_cachekeeper_coverage_associate(extension,identity,url);
    }
}
static void axs_cachekeeper_coverage_registration(id proxy, NSString *owner, NSMutableDictionary *home,
    NSMutableDictionary *group, NSMutableDictionary *extension, NSUInteger *groupUsed, NSUInteger *extensionUsed) {
    NSArray *roles=@[home,group,extension];NSMutableArray *before=[NSMutableArray new];
    for (NSDictionary *role in roles) [before addObject:[role copy]];
    axs_cachekeeper_coverage_registration_sample(proxy,owner,home,group,extension,groupUsed,extensionUsed);
    for (NSUInteger index=0;index<roles.count;index++) {
        NSMutableDictionary *role=roles[index];NSDictionary *old=before[index];
        NSUInteger observed=[role[@"observedSourceCount"] unsignedIntegerValue]-[old[@"observedSourceCount"] unsignedIntegerValue],issues=0;
        for (NSString *key in axs_cachekeeper_coverage_count_keys())
            if (![key isEqual:@"observedSourceCount"] && !(index==0 && [key isEqual:@"notProvidedCount"]))
                issues+=[role[key] unsignedIntegerValue]-[old[key] unsignedIntegerValue];
        NSString *state=observed ? (issues ? @"partial" : @"available") :
            ([role[@"invalidSourceCount"] unsignedIntegerValue]>[old[@"invalidSourceCount"] unsignedIntegerValue] ? @"invalid" :
             [role[@"missingSelectorCount"] unsignedIntegerValue]>[old[@"missingSelectorCount"] unsignedIntegerValue] ? @"missingSelector" : @"unavailable");
        if (index==0 && observed && !issues && [role[@"notProvidedCount"] unsignedIntegerValue]>[old[@"notProvidedCount"] unsignedIntegerValue]) state=@"notProvided";
        NSString *previous=role[@"_ownerSources"][owner];
        BOOL knownObserved=[role[@"_ownerObserved"][owner] boolValue] || observed>0;
        role[@"_ownerObserved"][owner]=@(knownObserved);
        if (previous && ![previous isEqual:state]) {
            if (knownObserved) state=@"partial";
            else if ([previous isEqual:@"invalid"] || [state isEqual:@"invalid"]) state=@"invalid";
            else if ([previous isEqual:@"missingSelector"] || [state isEqual:@"missingSelector"]) state=@"missingSelector";
        }
        role[@"_ownerSources"][owner]=state;
    }
}
static NSDictionary *axs_cachekeeper_coverage_finish_role(NSMutableDictionary *role, BOOL home, NSMutableSet *allURLs) {
    NSMutableDictionary *out=[NSMutableDictionary new];
    NSUInteger issues=0;
    for (NSString *key in axs_cachekeeper_coverage_count_keys()) {
        out[key]=role[key];
        if (![key isEqual:@"observedSourceCount"] && !(home && [key isEqual:@"notProvidedCount"])) issues += [role[key] unsignedIntegerValue];
    }
    BOOL observed=[role[@"observedSourceCount"] unsignedIntegerValue]>0;
    out[@"state"]=observed ? (issues ? @"partial" : @"available") :
        ([role[@"invalidSourceCount"] unsignedIntegerValue] ? @"invalid" : @"unavailable");
    if (observed) {
        NSDictionary *associations=role[@"_associations"];
        NSSet *urls=[NSSet setWithArray:associations.allValues];[allURLs unionSet:urls];
        out[@"registeredURLCount"]=@(urls.count);out[@"associationCount"]=@(associations.count);
    }
    return out;
}
static NSMutableDictionary *axs_cachekeeper_coverage_base(NSString *state) {
    return [@{@"schemaVersion":@1,@"state":state,@"scope":@"allSystemRegistrations",@"mode":@"systemMetadata",
        @"registeredURLIdentity":@"exactURLString",@"filesystemAccess":@"notChecked",@"cleanupEligibility":@"notGranted"} mutableCopy];
}
static BOOL axs_cachekeeper_coverage_number(id value) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) return NO;
    double number=[value doubleValue];return isfinite(number) && number>=0 && number==trunc(number) && number<=9007199254740991.0;
}
NSDictionary *axs_cachekeeper_container_coverage_projection(id coverage) {
    NSMutableDictionary *out=axs_cachekeeper_coverage_base(coverage ? @"invalid" : @"notObserved");
    if (![coverage isKindOfClass:NSDictionary.class]) return out;
    if (!axs_cachekeeper_coverage_number(coverage[@"schemaVersion"]) || [coverage[@"schemaVersion"] integerValue]!=1 ||
        ![@[@"available",@"partial",@"unavailable"] containsObject:coverage[@"state"]] ||
        ![@[@"available",@"unavailable",@"invalid",@"missingSelector"] containsObject:coverage[@"sourceState"]]) return out;
    if (![coverage[@"sourceState"] isEqual:@"available"]) {
        if (![coverage[@"state"] isEqual:@"unavailable"] || coverage[@"observedRegistrations"]) return out;
        out[@"state"]=@"unavailable";out[@"sourceState"]=coverage[@"sourceState"];return out;
    }
    for (NSString *key in @[@"observedRegistrations",@"invalidRegistrationCount",@"truncatedRegistrationCount",@"allRolesUniqueRegisteredURLCount"])
        if (!axs_cachekeeper_coverage_number(coverage[key])) return out;
    if ([coverage[@"observedRegistrations"] unsignedIntegerValue]>4096 ||
        [coverage[@"invalidRegistrationCount"] unsignedIntegerValue]>[coverage[@"observedRegistrations"] unsignedIntegerValue]) return out;
    id lower=coverage[@"countsAreLowerBounds"];
    if (![lower isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)lower)!=CFBooleanGetTypeID()) return out;
    NSMutableDictionary *roles=[NSMutableDictionary new];BOOL partial=NO;NSUInteger totalURLs=0,maxURLs=0;
    for (NSString *name in @[@"home",@"group",@"extension"]) {
        id role=coverage[name];
        if (![role isKindOfClass:NSDictionary.class] || ![@[@"available",@"partial",@"unavailable",@"invalid"] containsObject:role[@"state"]]) return out;
        NSMutableDictionary *projected=[@{@"state":role[@"state"]} mutableCopy];
        for (NSString *key in axs_cachekeeper_coverage_count_keys()) {
            if (!axs_cachekeeper_coverage_number(role[key])) return out;projected[key]=role[key];
        }
        NSUInteger sourceCount=[role[@"observedSourceCount"] unsignedIntegerValue],issues=0;
        if (sourceCount>[coverage[@"observedRegistrations"] unsignedIntegerValue]-[coverage[@"invalidRegistrationCount"] unsignedIntegerValue] ||
            ([name isEqual:@"home"] && [role[@"notProvidedCount"] unsignedIntegerValue]>sourceCount)) return out;
        for (NSString *key in axs_cachekeeper_coverage_count_keys())
            if (![key isEqual:@"observedSourceCount"] && !([name isEqual:@"home"] && [key isEqual:@"notProvidedCount"])) issues+=[role[key] unsignedIntegerValue];
        BOOL observed=sourceCount>0;
        BOOL emptyRegistry=[coverage[@"observedRegistrations"] unsignedIntegerValue]==0 &&
            ![coverage[@"invalidRegistrationCount"] unsignedIntegerValue] && ![coverage[@"truncatedRegistrationCount"] unsignedIntegerValue];
        BOOL exactEmpty=emptyRegistry && [role[@"state"] isEqual:@"available"];
        NSString *expected=observed ? (issues ? @"partial" : @"available") :
            ([role[@"invalidSourceCount"] unsignedIntegerValue] ? @"invalid" : @"unavailable");
        if (exactEmpty ? (issues || [role[@"notProvidedCount"] unsignedIntegerValue]) : ![role[@"state"] isEqual:expected]) return out;
        if (observed || exactEmpty) {
            if (!axs_cachekeeper_coverage_number(role[@"registeredURLCount"]) || !axs_cachekeeper_coverage_number(role[@"associationCount"]) ||
                [role[@"registeredURLCount"] unsignedLongLongValue]>[role[@"associationCount"] unsignedLongLongValue]) return out;
            NSUInteger associations=[role[@"associationCount"] unsignedIntegerValue],urls=[role[@"registeredURLCount"] unsignedIntegerValue];
            if ((associations>0 && urls==0) || (exactEmpty && associations) ||
                ([name isEqual:@"home"] && associations>sourceCount-[role[@"notProvidedCount"] unsignedIntegerValue])) return out;
            projected[@"registeredURLCount"]=role[@"registeredURLCount"];projected[@"associationCount"]=role[@"associationCount"];
            NSUInteger count=[role[@"registeredURLCount"] unsignedIntegerValue];totalURLs+=count;maxURLs=MAX(maxURLs,count);
        } else if (role[@"registeredURLCount"] || role[@"associationCount"]) return out;
        if (![role[@"state"] isEqual:@"available"]) partial=YES;
        roles[name]=projected;
    }
    partial=partial || [coverage[@"invalidRegistrationCount"] unsignedIntegerValue] || [coverage[@"truncatedRegistrationCount"] unsignedIntegerValue];
    NSUInteger unique=[coverage[@"allRolesUniqueRegisteredURLCount"] unsignedIntegerValue];
    if (unique>totalURLs || unique<maxURLs || [lower boolValue]!=partial ||
        ![coverage[@"state"] isEqual:partial ? @"partial" : @"available"]) return out;
    out[@"state"]=coverage[@"state"];out[@"sourceState"]=@"available";out[@"countsAreLowerBounds"]=lower;
    for (NSString *key in @[@"observedRegistrations",@"invalidRegistrationCount",@"truncatedRegistrationCount",@"allRolesUniqueRegisteredURLCount"]) out[key]=coverage[key];
    [out addEntriesFromDictionary:roles];return out;
}
static NSMutableDictionary *axs_cachekeeper_registry_inventory_base(NSString *state) {
    NSMutableDictionary *out=axs_cachekeeper_coverage_base(state);
    out[@"relationshipTokenMeaning"]=@"exactURLStringWithinInventory";
    out[@"relationshipTokenLifetime"]=@"thisInventoryOnly";out[@"physicalIdentity"]=@"notChecked";return out;
}
static BOOL axs_cachekeeper_registry_token(id value) {
    if (![value isKindOfClass:NSString.class] || ![value hasPrefix:@"resource-"]) return NO;
    NSString *suffix=[value substringFromIndex:9];
    return suffix.length && suffix.length<=6 && ![suffix hasPrefix:@"0"] &&
        [suffix rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location==NSNotFound &&
        suffix.integerValue<=36864;
}
NSDictionary *axs_cachekeeper_registry_inventory_projection(id registryInventory) {
    NSMutableDictionary *out=axs_cachekeeper_registry_inventory_base(registryInventory ? @"invalid" : @"notObserved");
    if (![registryInventory isKindOfClass:NSDictionary.class]) return out;
    NSDictionary *coverage=axs_cachekeeper_container_coverage_projection(registryInventory);
    if ([@[@"invalid",@"notObserved"] containsObject:coverage[@"state"]]) return out;
    [out addEntriesFromDictionary:coverage];
    if (![coverage[@"sourceState"] isEqual:@"available"]) {
        if (axs_cachekeeper_coverage_number(registryInventory[@"sourceSampledAt"])) out[@"sourceSampledAt"]=registryInventory[@"sourceSampledAt"];
        return out;
    }
    if (!axs_cachekeeper_coverage_number(registryInventory[@"sourceSampledAt"]) ||
        ![registryInventory[@"entries"] isKindOfClass:NSArray.class] || [registryInventory[@"entries"] count]>4096) return axs_cachekeeper_registry_inventory_base(@"invalid");
    NSMutableDictionary *entries=[NSMutableDictionary new],*ownersByToken=[NSMutableDictionary new];NSMutableSet *allTokens=[NSMutableSet new];
    NSMutableDictionary *roleTokens=[NSMutableDictionary new],*roleAssociations=[NSMutableDictionary new],*roleObserved=[NSMutableDictionary new];
    for (NSString *name in @[@"home",@"group",@"extension"]) {roleTokens[name]=[NSMutableSet new];roleAssociations[name]=@0;roleObserved[name]=@0;}
    NSUInteger homesNotProvided=0;
    for (id entry in registryInventory[@"entries"]) {
        if (![entry isKindOfClass:NSDictionary.class] || !axs_cachekeeper_bundle_id(entry[@"bundle"]) || entries[entry[@"bundle"]] ||
            !axs_cachekeeper_input_boolean(entry[@"displayEligible"]) ||
            ![@[@"system",@"user",@"thirdPartySystem",@"unknown"] containsObject:entry[@"sourceClassification"]] ||
            ![entry[@"relationships"] isKindOfClass:NSDictionary.class]) return axs_cachekeeper_registry_inventory_base(@"invalid");
        NSMutableDictionary *relations=[NSMutableDictionary new];
        for (NSString *name in @[@"home",@"group",@"extension"]) {
            id relation=entry[@"relationships"][name];
            if (![relation isKindOfClass:NSDictionary.class] || ![@[@"available",@"partial",@"notProvided",@"unavailable",@"invalid",@"missingSelector"] containsObject:relation[@"state"]] ||
                ([relation[@"state"] isEqual:@"notProvided"] && ![name isEqual:@"home"])) return axs_cachekeeper_registry_inventory_base(@"invalid");
            NSMutableDictionary *projected=[@{@"state":relation[@"state"]} mutableCopy];
            BOOL observed=[@[@"available",@"partial",@"notProvided"] containsObject:relation[@"state"]];
            if (observed) {
                if (![relation[@"tokens"] isKindOfClass:NSArray.class] || [relation[@"tokens"] count]>16384) return axs_cachekeeper_registry_inventory_base(@"invalid");
                NSMutableSet *tokens=[NSMutableSet new];
                for (id token in relation[@"tokens"]) {
                    if (!axs_cachekeeper_registry_token(token) || [tokens containsObject:token]) return axs_cachekeeper_registry_inventory_base(@"invalid");[tokens addObject:token];
                    NSMutableSet *owners=ownersByToken[token];if (!owners) ownersByToken[token]=owners=[NSMutableSet new];[owners addObject:entry[@"bundle"]];
                }
                if (([name isEqual:@"home"] && (tokens.count>1 || ([relation[@"state"] isEqual:@"available"] && tokens.count!=1))) ||
                    ([relation[@"state"] isEqual:@"notProvided"] && tokens.count)) return axs_cachekeeper_registry_inventory_base(@"invalid");
                projected[@"tokens"]=[tokens.allObjects sortedArrayUsingSelector:@selector(compare:)];
                [allTokens unionSet:tokens];
                [roleTokens[name] unionSet:tokens];
                roleAssociations[name]=@([roleAssociations[name] unsignedIntegerValue]+tokens.count);
                roleObserved[name]=@([roleObserved[name] unsignedIntegerValue]+1);
                if ([name isEqual:@"home"] && [relation[@"state"] isEqual:@"notProvided"]) homesNotProvided++;
            } else if (relation[@"tokens"]) return axs_cachekeeper_registry_inventory_base(@"invalid");
            relations[name]=projected;
        }
        NSMutableDictionary *projected=[@{@"bundle":entry[@"bundle"],@"displayEligible":entry[@"displayEligible"],@"sourceClassification":entry[@"sourceClassification"],@"relationships":relations} mutableCopy];
        if (entry[@"incrementalState"]) {
            if (![@[@"firstObserved",@"unchanged",@"revalidated",@"invalidated",@"notVerified"] containsObject:entry[@"incrementalState"]]) return axs_cachekeeper_registry_inventory_base(@"invalid");
            projected[@"incrementalState"]=entry[@"incrementalState"];
        }
        entries[entry[@"bundle"]]=projected;
    }
    for (NSString *name in @[@"home",@"group",@"extension"]) {
        NSDictionary *role=coverage[name];NSUInteger associations=[roleAssociations[name] unsignedIntegerValue];
        // Tokens deduplicate exact URLs per owner, so group/plugin association IDs can outnumber
        // tokens. Home has exactly one association key per owner and therefore must match exactly.
        if ([roleTokens[name] count]!=[role[@"registeredURLCount"] unsignedIntegerValue] ||
            associations>[role[@"associationCount"] unsignedIntegerValue] ||
            ([name isEqual:@"home"] && associations!=[role[@"associationCount"] unsignedIntegerValue]) ||
            [roleObserved[name] unsignedIntegerValue]>[role[@"observedSourceCount"] unsignedIntegerValue])
            return axs_cachekeeper_registry_inventory_base(@"invalid");
    }
    if (homesNotProvided>[coverage[@"home"][@"notProvidedCount"] unsignedIntegerValue]) return axs_cachekeeper_registry_inventory_base(@"invalid");
    if (entries.count>[coverage[@"observedRegistrations"] unsignedIntegerValue]-[coverage[@"invalidRegistrationCount"] unsignedIntegerValue] ||
        allTokens.count!=[coverage[@"allRolesUniqueRegisteredURLCount"] unsignedIntegerValue]) return axs_cachekeeper_registry_inventory_base(@"invalid");
    out[@"sourceSampledAt"]=registryInventory[@"sourceSampledAt"];
    out[@"entries"]=[entries.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[@"bundle"] compare:b[@"bundle"]];}];
    if (registryInventory[@"scopeObservation"]) {
        NSDictionary *scope=axs_cachekeeper_container_scope_projection(registryInventory[@"scopeObservation"],allTokens,ownersByToken);
        if (!scope) return axs_cachekeeper_registry_inventory_base(@"invalid");out[@"scopeObservation"]=scope;
    }
    if (registryInventory[@"removedFromProviderCacheCount"]) {
        if (!axs_cachekeeper_coverage_number(registryInventory[@"removedFromProviderCacheCount"])) return axs_cachekeeper_registry_inventory_base(@"invalid");
        out[@"removedFromProviderCacheCount"]=registryInventory[@"removedFromProviderCacheCount"];
    }
    return [out copy];
}
static NSDictionary *axs_cachekeeper_registry_scope_sample(NSDictionary *tokens,NSDictionary *ownersByToken) {
    NSMutableArray *accesses=[NSMutableArray new],*scopes=[NSMutableArray new];NSMutableDictionary *identities=[NSMutableDictionary new];
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+1;NSUInteger attempted=0;BOOL complete=YES;
    for (NSString *urlText in [tokens.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *token=tokens[urlText],*state=@"notChecked";NSNumber *scope=@0;
        if (attempted<4096 && NSProcessInfo.processInfo.systemUptime<deadline) {
            attempted++;NSError *error=nil;NSURL *url=[NSURL URLWithString:urlText];NSString *path=axs_cachekeeper_installation_path(url,&error);
            AxsCacheKeeperInstallationIdentity identity;int fd=path ? axs_cachekeeper_installation_open_root(path,&identity,AxsCacheKeeperInstallationContextRegistryBundle,&error) : -1;
            if (fd>=0) {
                BOOL stable=axs_cachekeeper_installation_recheck(fd,fd,NULL,path,@"root",identity,&error);close(fd);
                if (stable) {
                    NSString *key=[NSString stringWithFormat:@"%llu:%llu",(unsigned long long)identity.fd.st_dev,(unsigned long long)identity.fd.st_ino];
                    NSMutableDictionary *row=identities[key];
                    if (!row) {
                        row=[@{@"index":@(scopes.count+1),@"tokens":[NSMutableArray new],@"owners":[NSMutableSet new]} mutableCopy];
                        identities[key]=row;[scopes addObject:row];
                    }
                    [row[@"tokens"] addObject:token];[row[@"owners"] unionSet:ownersByToken[token] ?: [NSSet set]];scope=row[@"index"];state=@"observed";
                } else state=@"identityChanged";
            } else {
                NSInteger number=[error.userInfo[@"detail"][@"errno"] integerValue];
                state=number==ENOENT ? @"missing" : number==EACCES || number==EPERM ? @"unreadable" : error.code==6 ? @"identityChanged" : @"invalidRoot";
            }
        }
        if (![state isEqual:@"observed"]) complete=NO;
        [accesses addObject:@{@"token":token,@"state":state,@"scope":scope}];
    }
    NSMutableArray *closed=[NSMutableArray new];
    for (NSDictionary *scope in scopes) [closed addObject:@{@"index":scope[@"index"],@"tokens":[scope[@"tokens"] sortedArrayUsingSelector:@selector(compare:)],@"owners":[[scope[@"owners"] allObjects] sortedArrayUsingSelector:@selector(compare:)]}];
    return @{@"schemaVersion":@1,@"state":complete ? @"complete" : @"partial",@"identityBasis":@"rootDeviceInodeAtObservation",@"scopeLifetime":@"thisInventoryOnly",@"deletionAuthorization":@"notGranted",@"accesses":accesses,@"scopes":closed};
}
static NSDictionary *axs_cachekeeper_registry_inventory_finish(NSDictionary *coverage,NSDictionary *registry,NSDictionary *apps,
    NSMutableDictionary *home,NSMutableDictionary *group,NSMutableDictionary *extension,NSNumber *sampledAt,NSDictionary *incremental,NSUInteger removed,NSDictionary **privatePlan) {
    NSMutableDictionary *out=[coverage mutableCopy];out[@"sourceSampledAt"]=sampledAt;
    NSMutableSet *urls=[NSMutableSet new];for (NSDictionary *role in @[home,group,extension]) [urls addObjectsFromArray:[role[@"_associations"] allValues]];
    NSMutableDictionary *tokens=[NSMutableDictionary new];
    for (NSString *url in [urls.allObjects sortedArrayUsingSelector:@selector(compare:)]) tokens[url]=[NSString stringWithFormat:@"resource-%lu",(unsigned long)tokens.count+1];
    // Index each validated association once; rebuilding it for every registration is quadratic.
    NSMutableDictionary *ownersByRole=[NSMutableDictionary new],*ownersByToken=[NSMutableDictionary new],*rolesByToken=[NSMutableDictionary new];
    for (NSString *name in @[@"home",@"group",@"extension"]) {
        NSDictionary *role=[name isEqual:@"home"] ? home : [name isEqual:@"group"] ? group : extension;
        NSMutableDictionary *owners=[NSMutableDictionary new];
        for (NSString *identity in role[@"_associations"]) {
            NSString *owner=[name isEqual:@"extension"] ? role[@"_pluginOwners"][identity] :
                [identity substringToIndex:[identity rangeOfString:@":"].location];
            if (!owner) continue;
            NSMutableSet *related=owners[owner];if (!related) owners[owner]=related=[NSMutableSet new];
            [related addObject:tokens[role[@"_associations"][identity]]];
            NSString *token=tokens[role[@"_associations"][identity]];NSMutableSet *allOwners=ownersByToken[token];if (!allOwners) ownersByToken[token]=allOwners=[NSMutableSet new];[allOwners addObject:owner];
            if (privatePlan) {NSMutableSet *roles=rolesByToken[token];if (!roles) rolesByToken[token]=roles=[NSMutableSet new];[roles addObject:name];}
        }
        ownersByRole[name]=owners;
    }
    NSMutableArray *entries=[NSMutableArray new];
    for (NSString *bundle in [registry.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSMutableDictionary *relations=[NSMutableDictionary new];
        for (NSString *name in @[@"home",@"group",@"extension"]) {
            NSDictionary *role=[name isEqual:@"home"] ? home : [name isEqual:@"group"] ? group : extension;
            NSString *state=role[@"_ownerSources"][bundle] ?: @"unavailable";
            NSSet *related=ownersByRole[name][bundle] ?: [NSSet set];
            // Revocation can occur after an earlier owner's sampling; neither owner keeps a false complete relation.
            if ([role[@"invalidAssociationCount"] unsignedIntegerValue] && [@[@"available",@"notProvided"] containsObject:state]) state=@"partial";
            NSMutableDictionary *relation=[@{@"state":state} mutableCopy];
            if ([@[@"available",@"partial",@"notProvided"] containsObject:state]) relation[@"tokens"]=[related.allObjects sortedArrayUsingSelector:@selector(compare:)];
            relations[name]=relation;
        }
        BOOL eligible=apps[bundle]!=nil;NSString *type=registry[bundle];
        [entries addObject:@{@"bundle":bundle,@"displayEligible":@(eligible),@"sourceClassification":[type isEqual:@"System"] ? (eligible ? @"thirdPartySystem" : @"system") : [type isEqual:@"User"] ? @"user" : @"unknown",@"relationships":relations,@"incrementalState":incremental[bundle] ?: @"notVerified"}];
    }
    out[@"entries"]=entries;out[@"scopeObservation"]=axs_cachekeeper_registry_scope_sample(tokens,ownersByToken);out[@"removedFromProviderCacheCount"]=@(removed);
    NSDictionary *projection=axs_cachekeeper_registry_inventory_projection(out);
    if (privatePlan) {
        NSMutableArray *roots=[NSMutableArray new];
        // Derive the private plan from the same validated/revocable association tables.
        // Public tokens retain only this observation's relation, never the raw URL or plugin ID.
        for (NSString *urlText in [tokens.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *token=tokens[urlText];NSSet *roles=rolesByToken[token];
            NSURL *url=[NSURL URLWithString:urlText];
            if (url.isFileURL && [ownersByToken[token] count])
                [roots addObject:@{@"token":token,@"url":url,@"owners":[[ownersByToken[token] allObjects] sortedArrayUsingSelector:@selector(compare:)],
                    @"roles":[roles.allObjects sortedArrayUsingSelector:@selector(compare:)]}];
        }
        *privatePlan=@{@"state":projection[@"state"],@"sourceSampledAt":sampledAt,@"registry":projection,@"roots":[roots copy]};
    }
    return projection;
}
NSArray *axs_cachekeeper_installed_applications_with_capacity_plan(NSMutableDictionary *cache, NSDictionary **coverage, NSDictionary **registryInventory, NSDictionary **privatePlan, NSError **error) {
    if (error) *error=nil;
    if (privatePlan) *privatePlan=nil;
    NSNumber *sampledAt=@((unsigned long long)NSDate.date.timeIntervalSince1970);
    NSString *sourceState=nil;
    id manager=axs_cachekeeper_coverage_property(NSClassFromString(@"LSApplicationWorkspace"),@"defaultWorkspace",&sourceState);
    id installed=manager ? axs_cachekeeper_coverage_property(manager,@"allInstalledApplications",&sourceState) : nil;
    if (![installed isKindOfClass:NSArray.class]) {
        if (installed) sourceState=@"invalid";
        if (coverage) {NSMutableDictionary *failure=axs_cachekeeper_coverage_base(@"unavailable");failure[@"sourceState"]=sourceState;*coverage=[failure copy];}
        if (registryInventory) {NSMutableDictionary *failure=axs_cachekeeper_registry_inventory_base(@"unavailable");failure[@"sourceState"]=sourceState ?: @"unavailable";failure[@"sourceSampledAt"]=sampledAt;*registryInventory=[failure copy];}
        axs_cachekeeper_installation_error(error,7,@"系统应用列表不可用",@"registry",@"enumerate",0);return nil;
    }
    BOOL sample=coverage || registryInventory || privatePlan;
    NSMutableDictionary *home=sample ? axs_cachekeeper_coverage_role() : nil,*group=sample ? axs_cachekeeper_coverage_role() : nil,
        *extension=sample ? axs_cachekeeper_coverage_role() : nil,*registry=[NSMutableDictionary new];
    NSUInteger registrations=0,invalidRegistrations=0,groupUsed=0,extensionUsed=0;
    NSMutableDictionary *apps=[NSMutableDictionary new],*nextCache=[NSMutableDictionary new],*incremental=[NSMutableDictionary new];
    for (id proxy in installed) { @autoreleasepool {
        NSString *type=axs_cachekeeper_installation_property(proxy,@"applicationType");
        NSURL *url=axs_cachekeeper_installation_property(proxy,@"bundleURL");
        NSString *bundle=axs_cachekeeper_installation_property(proxy,@"applicationIdentifier");
        if (sample && registrations<4096) {
            registrations++;
            if (axs_cachekeeper_bundle_id(bundle)) {
                NSString *classification=[type isKindOfClass:NSString.class] ? type : @"unknown",*previousType=registry[bundle];
                registry[bundle]=previousType && ![previousType isEqual:classification] ? @"unknown" : classification;
                axs_cachekeeper_coverage_registration(proxy,bundle,home,group,extension,&groupUsed,&extensionUsed);
            }
            else invalidRegistrations++;
        }
        if (!axs_cachekeeper_bundle_id(bundle)) continue;
        NSDictionary *previous=cache[bundle];
        BOOL container=[url isKindOfClass:NSURL.class] && axs_cachekeeper_container_bundle_path(url.path);
        BOOL missingLocation=![url isKindOfClass:NSURL.class] || !url.isFileURL || !url.path.length;
        // Preserve only an already established display classification when LS temporarily omits the URL.
        // The unavailable snapshot below still evicts every former deletion identity and build value.
        BOOL knownThirdParty=missingLocation && [previous[@"entry"][@"source"] isEqual:@"troll"];
        if ([type isEqual:@"System"] && ((!container && !knownThirdParty) || [bundle hasPrefix:@"com.apple."])) continue;
        NSString *name=axs_cachekeeper_installation_property(proxy,@"localizedName");
        NSDictionary *app=axs_cachekeeper_application_entry(bundle,name,type,url);if (!app) continue;
        NSString *effectiveName=app[@"name"];
        NSString *systemVersion=axs_cachekeeper_installation_property(proxy,@"shortVersionString");
        NSError *installationError=nil;
        NSDictionary *snapshot=previous[@"installation"];
        // Existing packages get bounded stat checks. Only new/changed packages re-read Info.plist.
        if (!snapshot || !axs_cachekeeper_validate_installation_snapshot_with_context(snapshot,url,systemVersion,AxsCacheKeeperInstallationContextRegistryBundle,nil))
            snapshot=axs_cachekeeper_installation_snapshot_with_context(url,bundle,systemVersion,AxsCacheKeeperInstallationContextRegistryBundle,&installationError);
        incremental[bundle]=![snapshot[@"installationState"] isEqual:@"verified"] ? ([previous[@"installation"][@"installationState"] isEqual:@"verified"] ? @"invalidated" : @"notVerified") :
            !previous ? @"firstObserved" : snapshot==previous[@"installation"] ? @"unchanged" : @"revalidated";
        NSDictionary *cached=previous[@"entry"];
        NSString *source=[type isEqual:@"System"] ? @"troll" : @"user";
        if (snapshot && snapshot==previous[@"installation"] && [cached[@"name"] isEqual:effectiveName] && [cached[@"source"] isEqual:source]) {
            apps[bundle]=cached;nextCache[bundle]=previous;continue;
        }
        NSString *pinyin=[cached[@"name"] isEqual:effectiveName] ? cached[@"pinyin"] : nil;
        if (!pinyin) {
            pinyin=[effectiveName stringByApplyingTransform:NSStringTransformMandarinToLatin reverse:NO] ?: effectiveName;
            pinyin=[pinyin stringByApplyingTransform:NSStringTransformStripCombiningMarks reverse:NO] ?: pinyin;
        }
        NSMutableDictionary *entry=[app mutableCopy];entry[@"source"]=source;entry[@"pinyin"]=pinyin;
        entry[@"installationState"]=snapshot[@"installationState"] ?: @"unavailable";
        if (snapshot[@"version"]) entry[@"version"]=snapshot[@"version"];
        if (snapshot[@"build"]) entry[@"build"]=snapshot[@"build"];
        if (installationError) entry[@"installationError"]=installationError.localizedDescription;
        apps[bundle]=[entry copy];
        // Failed snapshots evict the former identity; the visible APP remains with an explicit state.
        nextCache[bundle]=snapshot ? @{@"installation":snapshot,@"entry":apps[bundle]} : @{@"entry":apps[bundle]};
    }}
    if (sample) {
        NSMutableSet *allURLs=[NSMutableSet new];
        NSDictionary *h=axs_cachekeeper_coverage_finish_role(home,YES,allURLs),*g=axs_cachekeeper_coverage_finish_role(group,NO,allURLs),
            *e=axs_cachekeeper_coverage_finish_role(extension,NO,allURLs);
        NSUInteger truncated=[installed count]-registrations;
        // Empty registry is an observed empty source, unlike a missing getter or nil response.
        if (![installed count]) {
            NSMutableDictionary *empty=[h mutableCopy];empty[@"state"]=@"available";empty[@"registeredURLCount"]=@0;empty[@"associationCount"]=@0;
            h=empty;g=empty;e=empty;
        }
        BOOL partial=invalidRegistrations || truncated || ![h[@"state"] isEqual:@"available"] || ![g[@"state"] isEqual:@"available"] || ![e[@"state"] isEqual:@"available"];
        NSMutableDictionary *result=axs_cachekeeper_coverage_base(partial ? @"partial" : @"available");
        [result addEntriesFromDictionary:@{@"sourceState":@"available",@"observedRegistrations":@(registrations),@"invalidRegistrationCount":@(invalidRegistrations),
            @"truncatedRegistrationCount":@(truncated),@"allRolesUniqueRegisteredURLCount":@(allURLs.count),@"countsAreLowerBounds":@(partial),@"home":h,@"group":g,@"extension":e}];
        if (coverage) *coverage=[result copy];
        NSUInteger removed=0;for (NSString *bundle in cache) if (!nextCache[bundle]) removed++;
        if (registryInventory || privatePlan) {
            NSDictionary *inventory=axs_cachekeeper_registry_inventory_finish(result,registry,apps,home,group,extension,sampledAt,incremental,removed,privatePlan);
            if (registryInventory) *registryInventory=inventory;
        }
    }
    [cache setDictionary:nextCache];
    return [apps.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[@"id"] compare:b[@"id"]];}];
}
NSArray *axs_cachekeeper_installed_applications_with_registry_inventory(NSMutableDictionary *cache, NSDictionary **coverage, NSDictionary **registryInventory, NSError **error) {
    return axs_cachekeeper_installed_applications_with_capacity_plan(cache,coverage,registryInventory,NULL,error);
}
NSArray *axs_cachekeeper_installed_applications_with_container_coverage(NSMutableDictionary *cache, NSDictionary **coverage, NSError **error) {
    return axs_cachekeeper_installed_applications_with_registry_inventory(cache,coverage,NULL,error);
}
NSArray *axs_cachekeeper_installed_applications(NSMutableDictionary *cache, NSError **error) {
    return axs_cachekeeper_installed_applications_with_container_coverage(cache,NULL,error);
}
